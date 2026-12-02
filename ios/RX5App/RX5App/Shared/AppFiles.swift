import Foundation

/// Where the app keeps its own files. Nothing here ever refers to the recorder's card.
enum AppFiles {
    /// Finished MP4s (`<basename>.mp4`).
    static var videosDirectory: URL { directory(in: .applicationSupportDirectory, "Videos") }
    /// In-progress `.TS` downloads and their `.part` files (kept for resuming).
    static var incomingDirectory: URL { directory(in: .applicationSupportDirectory, "Incoming") }
    /// Thumbnail JPEGs (`<name>.jpg`); the system may purge this folder, they are re-fetched on demand.
    static var thumbnailsDirectory: URL { directory(in: .cachesDirectory, "thumbs") }

    /// `2026_1116_080736_020A.TS` -> `2026_1116_080736_020A`
    static func baseName(of recordingName: String) -> String {
        (recordingName as NSString).deletingPathExtension
    }

    static func mp4URL(forRecordingNamed name: String) -> URL {
        videosDirectory.appendingPathComponent(baseName(of: name)).appendingPathExtension("mp4")
    }

    static func incomingTSURL(forRecordingNamed name: String) -> URL {
        incomingDirectory.appendingPathComponent(baseName(of: name)).appendingPathExtension("TS")
    }

    /// Bytes of a `.part` file left by an interrupted download (0 when there is none).
    static func partialBytes(forRecordingNamed name: String) -> Int64 {
        let part = incomingTSURL(forRecordingNamed: name).appendingPathExtension("part")
        let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size]) as? NSNumber
        return size?.int64Value ?? 0
    }

    /// Deletes `.<name>.mp4.partial` files that a crashed remux left in the Videos folder.
    static func removeStalePartialVideos() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: videosDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in urls where url.lastPathComponent.hasPrefix(".") && url.pathExtension == "partial" {
            try? fm.removeItem(at: url)
        }
    }

    private static func directory(in base: FileManager.SearchPathDirectory, _ name: String) -> URL {
        var url = FileManager.default.urls(for: base, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            // Failing to create the folder surfaces as an error on the first write into it.
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if base == .applicationSupportDirectory {
                // Hundreds of MB of dashcam video do not belong in the iCloud / device backup.
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? url.setResourceValues(values)
            }
        }
        return url
    }
}
