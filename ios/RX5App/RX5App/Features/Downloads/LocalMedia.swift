import AVFoundation
import SwiftUI
import UIKit

/// First-frame thumbnail and length of a downloaded MP4, read from the file on the phone (no network).
final class LocalMediaInfo {
    let thumbnail: UIImage?
    /// Seconds; nil when the file could not be read.
    let duration: Double?

    init(thumbnail: UIImage?, duration: Double?) {
        self.thumbnail = thumbnail
        self.duration = duration
    }
}

enum LocalMedia {
    private static let cache = NSCache<NSString, LocalMediaInfo>()
    /// Reads in progress, so several readers of the same file (hero card, its title, the backdrop) share one.
    private static var inFlight: [NSString: Task<LocalMediaInfo, Never>] = [:]

    static func cached(_ video: LocalVideo) -> LocalMediaInfo? {
        cache.object(forKey: key(video))
    }

    static func load(_ video: LocalVideo) async -> LocalMediaInfo {
        if let hit = cached(video) { return hit }
        let key = key(video)
        if let running = inFlight[key] { return await running.value }
        let url = video.url
        // Not tied to the first caller: a reader that disappears does not cancel (and cache) a half read.
        let task = Task { await read(url: url) }
        inFlight[key] = task
        let info = await task.value
        cache.setObject(info, forKey: key)
        inFlight[key] = nil
        return info
    }

    private static func key(_ video: LocalVideo) -> NSString {
        "\(video.baseName)-\(video.size)" as NSString
    }

    private static func read(url: URL) async -> LocalMediaInfo {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 270)
        var thumbnail: UIImage?
        if let (cgImage, _) = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)) {
            thumbnail = UIImage(cgImage: cgImage)
        }
        var duration: Double?
        if let time = try? await asset.load(.duration), time.isNumeric {
            duration = time.seconds
        }
        return LocalMediaInfo(thumbnail: thumbnail, duration: duration)
    }
}

/// Loads (once, then from cache) the info for one video and hands it to `content`.
struct LocalMediaReader<Content: View>: View {
    let video: LocalVideo?
    @ViewBuilder let content: (LocalMediaInfo?) -> Content

    /// What was read, with the id it belongs to (so a reused view never shows another video's frame).
    @State private var loaded: (id: String, info: LocalMediaInfo)?

    var body: some View {
        content(currentInfo)
            .task(id: video?.id) {
                guard let video else { return }
                let info = await LocalMedia.load(video)
                loaded = (video.id, info)
            }
    }

    private var currentInfo: LocalMediaInfo? {
        guard let video else { return nil }
        if let loaded, loaded.id == video.id { return loaded.info }
        return LocalMedia.cached(video)
    }
}

/// 16:9 first frame of a downloaded video, with a placeholder until it is read.
struct LocalThumbnail: View {
    let video: LocalVideo
    var cornerRadius: CGFloat = RX.Radius.thumbnail

    var body: some View {
        LocalMediaReader(video: video) { info in
            ZStack {
                RX.placeholder
                if let image = info?.thumbnail {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(RX.textSecondary)
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .accessibilityHidden(true)
    }
}

extension View {
    /// Background from a downloaded video's first frame.
    func glassBackdrop(localVideo: LocalVideo?) -> some View {
        background {
            LocalMediaReader(video: localVideo) { info in
                GlassBackdrop(image: info?.thumbnail).equatable()
            }
        }
    }
}
