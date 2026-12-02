import Combine
import Foundation
import RX5Kit

/// One MP4 the app has downloaded (the app's own copy; the recorder is never touched from here).
struct LocalVideo: Identifiable, Equatable {
    var id: String { baseName }
    let baseName: String
    let url: URL
    let size: Int64
    /// Segment start from the file name (recorder clock). Nil if the name is not a recorder name.
    let start: Date?
    let lens: Lens?
    let sequence: Int

    /// `YYYY_MMDD_HHMMSS_NNNX`
    init(url: URL, size: Int64) {
        self.url = url
        self.size = size
        self.baseName = url.deletingPathExtension().lastPathComponent
        let parts = baseName.split(separator: "_", omittingEmptySubsequences: false)
        if parts.count == 4, parts[3].count == 4, parts.prefix(3).allSatisfy({ $0.allSatisfy(\.isASCII) }),
           let year = Int(parts[0]), let md = Int(parts[1]), let hms = Int(parts[2]),
           let sequence = Int(parts[3].prefix(3)), let lens = Lens(rawValue: String(parts[3].suffix(1)).uppercased()) {
            var components = DateComponents()
            components.year = year
            components.month = md / 100
            components.day = md % 100
            components.hour = hms / 10000
            components.minute = (hms / 100) % 100
            components.second = hms % 100
            self.start = Calendar(identifier: .gregorian).date(from: components)
            self.lens = lens
            self.sequence = sequence
        } else {
            self.start = nil
            self.lens = nil
            self.sequence = 0
        }
    }

    var title: String { start.map(Format.start) ?? baseName }
}

/// The MP4s in `Application Support/Videos`.
final class LocalVideoStore: ObservableObject {
    @Published private(set) var videos: [LocalVideo] = []
    @Published private(set) var errorMessage: String?

    init() {
        AppFiles.removeStalePartialVideos()
        reload()
    }

    func reload() {
        let directory = AppFiles.videosDirectory
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])
            videos = urls
                .filter { $0.pathExtension.lowercased() == "mp4" } // finished files only; the remux temp is `.<name>.mp4.partial`
                .map { url in
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    return LocalVideo(url: url, size: Int64(size))
                }
                .sorted { ($0.start ?? .distantPast, $0.sequence) > ($1.start ?? .distantPast, $1.sequence) }
            errorMessage = nil
        } catch {
            errorMessage = "讀不到已下載的影片:\(error.localizedDescription)"
        }
    }

    func contains(recordingNamed name: String) -> Bool {
        let base = AppFiles.baseName(of: name)
        return videos.contains { $0.baseName == base }
    }

    func video(forRecordingNamed name: String) -> LocalVideo? {
        let base = AppFiles.baseName(of: name)
        return videos.first { $0.baseName == base }
    }

    /// Deletes the app's own MP4. Returns an error message, or nil on success.
    func delete(_ video: LocalVideo) -> String? {
        do {
            try FileManager.default.removeItem(at: video.url)
            reload()
            return nil
        } catch {
            return "刪除失敗:\(error.localizedDescription)"
        }
    }
}
