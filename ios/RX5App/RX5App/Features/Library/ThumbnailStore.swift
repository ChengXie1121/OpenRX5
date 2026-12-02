import Combine
import Foundation
import RX5Kit
import UIKit

/// What one thumbnail shows. Each row observes only its own slot, so a thumbnail arriving redraws
/// that row and nothing else.
final class ThumbnailSlot: ObservableObject {
    @Published fileprivate(set) var image: UIImage?
    @Published fileprivate(set) var failed = false
    /// Bumped when fetching may start again (after a download, or pull to refresh); rows use it in `.task(id:)`.
    @Published fileprivate(set) var generation = 0
}

/// Lazy thumbnails for the library. A thumbnail costs one Range request for the first 256 KB of the
/// `.TS` plus a decode of its first keyframe, then is cached as JPEG in `Caches/thumbs/<name>.jpg`.
///
/// The recorder's file server handles one request at a time, so this store never works on more than
/// one file, and it stops completely while a download runs: `pause()` cancels the request in flight
/// and drops everything still queued; `resume()` bumps every slot's `generation` so visible rows ask again.
///
/// The store itself publishes nothing: views observe a `ThumbnailSlot` from `slot(for:)`.
final class ThumbnailStore: ObservableObject {
    private var slots: [String: ThumbnailSlot] = [:]
    /// Shared slot for views that have no file; never changes.
    private let emptySlot = ThumbnailSlot()

    private let queue: FileTransferQueue
    private var pending: [RecordingFile] = []
    /// Names whose disk cache is being read off the main thread.
    private var diskReads: Set<String> = []
    /// Disk reads whose row went away; a miss is then not queued for the network.
    private var abandonedReads: Set<String> = []
    private var worker: Task<Void, Never>?
    private var workerID = UUID()
    private(set) var isPaused = false

    init(queue: FileTransferQueue) {
        self.queue = queue
    }

    func slot(for name: String?) -> ThumbnailSlot {
        guard let name else { return emptySlot }
        if let slot = slots[name] { return slot }
        let slot = ThumbnailSlot()
        slots[name] = slot
        return slot
    }

    // MARK: requests

    /// Shows the cached JPEG (read and decoded off the main thread), otherwise queues `file` unless it
    /// failed before or is already waiting. Network fetches are ignored while paused.
    func request(_ file: RecordingFile) {
        let name = file.name
        let slot = slot(for: name)
        guard slot.image == nil else { return }
        abandonedReads.remove(name)
        guard !diskReads.contains(name) else { return }
        diskReads.insert(name)
        let url = Self.url(for: name)
        Task {
            let cached = await Task.detached(priority: .userInitiated) { Self.loadFromDisk(url) }.value
            diskReads.remove(name)
            let abandoned = abandonedReads.remove(name) != nil
            if let cached {
                slot.image = cached
            } else if !abandoned {
                enqueue(file)
            }
        }
    }

    private func enqueue(_ file: RecordingFile) {
        let slot = slot(for: file.name)
        guard slot.image == nil, !isPaused, !slot.failed, !pending.contains(file) else { return }
        pending.append(file)
        startWorkerIfNeeded()
    }

    /// A row scrolled away before its turn: it no longer needs a thumbnail. A fetch already running finishes.
    func cancelRequest(_ file: RecordingFile) {
        pending.removeAll { $0 == file }
        if diskReads.contains(file.name) { abandonedReads.insert(file.name) }
    }

    /// Download is starting: nothing may compete with it.
    func pause() {
        isPaused = true
        pending.removeAll()
        worker?.cancel()
        worker = nil
        workerID = UUID()
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        for slot in slots.values { slot.generation += 1 }
    }

    /// Pull to refresh: thumbnails that failed get another chance.
    func forgetFailures() {
        for slot in slots.values {
            slot.failed = false
            slot.generation += 1
        }
    }

    // MARK: worker

    private func startWorkerIfNeeded() {
        guard worker == nil else { return }
        let id = UUID()
        workerID = id
        worker = Task { await drain(id: id) }
    }

    private func drain(id: UUID) async {
        while workerID == id, !Task.isCancelled, !pending.isEmpty {
            await make(pending.removeFirst())
        }
        if workerID == id { worker = nil }
    }

    private func make(_ file: RecordingFile) async {
        do {
            let head = try await queue.fetchHead(of: file)
            try Task.checkCancellation()
            let jpeg = try await Task.detached(priority: .utility) { try Self.makeJPEG(fromHead: head) }.value
            try Task.checkCancellation()
            Self.writeToDisk(jpeg, name: file.name)
            if let image = UIImage(data: jpeg) { slot(for: file.name).image = image }
        } catch is CancellationError {
            return // paused for a download; the row asks again after resume()
        } catch {
            slot(for: file.name).failed = true
        }
    }

    // MARK: decoding and disk cache

    private nonisolated static let thumbnailWidth: CGFloat = 320

    private nonisolated static func makeJPEG(fromHead head: Data) throws -> Data {
        let cgImage = try TSThumbnailer.thumbnail(fromHead: head)
        let source = UIImage(cgImage: cgImage)
        let size = CGSize(width: thumbnailWidth, height: (thumbnailWidth * source.size.height / source.size.width).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            source.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = scaled.jpegData(compressionQuality: 0.75) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private static func url(for name: String) -> URL {
        AppFiles.thumbnailsDirectory.appendingPathComponent(AppFiles.baseName(of: name)).appendingPathExtension("jpg")
    }

    /// Runs off the main thread: reads the JPEG and decodes it so the first draw does no work.
    private nonisolated static func loadFromDisk(_ url: URL) -> UIImage? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    private static func writeToDisk(_ jpeg: Data, name: String) {
        // The cache is only an optimisation: if the write fails the thumbnail is still shown from memory.
        try? jpeg.write(to: url(for: name), options: .atomic)
    }
}
