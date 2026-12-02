import Combine
import Foundation
import RX5Kit
import UIKit

/// Runs the one active download: recorder -> `Incoming/<name>.TS` -> MP4 remux -> `Videos/<name>.mp4`.
///
/// Only one download at a time. The recorder's file server gives a second simultaneous download only
/// 128 bytes (PROTOCOL.md 0.1), so the UI disables the download buttons while one is running instead
/// of queuing a second request that would hold the user's attention for another four minutes.
final class DownloadCenter: ObservableObject {
    enum State: Equatable {
        case idle
        case downloading(name: String, received: Int64, total: Int64)
        case remuxing(name: String, fraction: Double)
        case failed(name: String, message: String)
        case finished(name: String)
    }

    @Published private(set) var state = State.idle

    /// Called after the Videos folder may have changed (MP4 written, or a remux failed), so the downloaded list reloads.
    var onVideoSaved: (() -> Void)?

    private let queue: FileTransferQueue
    private let thumbnails: ThumbnailStore
    private var task: Task<Void, Never>?

    init(queue: FileTransferQueue, thumbnails: ThumbnailStore) {
        self.queue = queue
        self.thumbnails = thumbnails
    }

    /// True while bytes are moving or the MP4 is being written. Live view and thumbnails stay off meanwhile.
    var isBusy: Bool {
        switch state {
        case .downloading, .remuxing: return true
        default: return false
        }
    }

    var activeName: String? {
        switch state {
        case .downloading(let name, _, _), .remuxing(let name, _): return name
        default: return nil
        }
    }

    /// Starts (or resumes) a download. Does nothing if one is already running.
    func start(_ file: RecordingFile) {
        guard !isBusy else { return }
        let name = file.name
        if FileManager.default.fileExists(atPath: AppFiles.mp4URL(forRecordingNamed: name).path) {
            // Already downloaded: never download or remux over it.
            state = .finished(name: name)
            onVideoSaved?()
            return
        }
        if let problem = Self.diskSpaceProblem(forBytes: file.size) {
            state = .failed(name: name, message: problem)
            return
        }
        thumbnails.pause()
        UIApplication.shared.isIdleTimerDisabled = true
        state = .downloading(name: name, received: AppFiles.partialBytes(forRecordingNamed: name), total: file.size)
        task = Task { await run(file) }
    }

    /// Cancels a running download. The `.part` file stays so the next start resumes where it stopped.
    func cancel() {
        guard case .downloading = state else { return }
        task?.cancel()
    }

    func dismissResult() {
        switch state {
        case .failed, .finished: state = .idle
        default: break
        }
    }

    private func run(_ file: RecordingFile) async {
        let name = file.name
        let ts = AppFiles.incomingTSURL(forRecordingNamed: name)
        let mp4 = AppFiles.mp4URL(forRecordingNamed: name)
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            thumbnails.resume()
            task = nil
        }

        do {
            let throttle = ProgressThrottle()
            try await queue.download(file, to: ts) { [self] received, total in
                guard throttle.shouldFire(final: received == total) else { return }
                Task { @MainActor in updateDownload(name: name, received: received, total: total) }
            }
        } catch is CancellationError {
            state = .idle // .part kept, the detail screen offers "繼續下載"
            return
        } catch {
            fail(name, ErrorText.describe(error), keepsPartial: AppFiles.partialBytes(forRecordingNamed: name) > 0)
            return
        }

        state = .remuxing(name: name, fraction: 0)
        do {
            try await MP4Remuxer.remux(tsURL: ts, to: mp4) { [self] fraction in
                Task { @MainActor in updateRemux(name: name, fraction: fraction) }
            }
        } catch MediaError.outputExists {
            // The MP4 appeared after start() checked: it is not ours, so it stays untouched and the TS is not needed.
            // Return here so the empty-file cleanup below never touches a file this run didn't create.
            try? FileManager.default.removeItem(at: ts)
            state = .finished(name: name)
            onVideoSaved?()
            return
        } catch {
            // MP4Remuxer already removed its own partial output and never touches an existing MP4.
            // A complete but unusable TS is not worth keeping.
            try? FileManager.default.removeItem(at: ts)
            onVideoSaved?()
            fail(name, ErrorText.describe(error), keepsPartial: false)
            return
        }
        do {
            try Self.requireNonEmpty(mp4)
        } catch {
            // This run just created `mp4` (outputExists was handled above), so it is ours to delete.
            try? FileManager.default.removeItem(at: mp4)
            try? FileManager.default.removeItem(at: ts)
            onVideoSaved?()
            fail(name, ErrorText.describe(error), keepsPartial: false)
            return
        }
        // Remove the temporary TS only after the MP4 exists. If this fails the MP4 is still good; say so.
        do {
            try FileManager.default.removeItem(at: ts)
            state = .finished(name: name)
        } catch {
            state = .failed(name: name, message: "影片已存好,但清除暫存檔失敗:\(error.localizedDescription)")
        }
        onVideoSaved?()
    }

    private func updateDownload(name: String, received: Int64, total: Int64) {
        guard case .downloading(let current, let old, _) = state, current == name else { return }
        state = .downloading(name: name, received: max(old, received), total: total)
    }

    private func updateRemux(name: String, fraction: Double) {
        guard case .remuxing(let current, _) = state, current == name else { return }
        state = .remuxing(name: name, fraction: fraction)
    }

    private func fail(_ name: String, _ message: String, keepsPartial: Bool) {
        let suffix = keepsPartial ? "已下載的部分有保留,按「繼續下載」會從中斷處接續。" : ""
        state = .failed(name: name, message: message + (suffix.isEmpty ? "" : "\n" + suffix))
    }

    private static func requireNonEmpty(_ url: URL) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw MediaError.writer("輸出檔是空的") }
    }

    /// Needs room for the TS and the MP4 at the same time, plus a margin.
    private static func diskSpaceProblem(forBytes size: Int64) -> String? {
        let values = try? AppFiles.videosDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return nil }
        let needed = size * 2 + 200_000_000
        guard free < needed else { return nil }
        return "手機剩餘空間不足:需要約 \(Format.bytes(needed)),目前只有 \(Format.bytes(free))。清出空間後再試。"
    }
}

/// Limits UI updates from the download callback (fired for every network chunk) to about five a second.
private nonisolated final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast

    func shouldFire(final: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard final || now.timeIntervalSince(last) >= 0.2 else { return false }
        last = now
        return true
    }
}
