import RX5Kit
import SwiftUI
import UIKit

/// One recording in the library grid: 16:9 thumbnail over time and length/size, on frosted glass.
struct RecordingTile: View {
    let group: RecordingGroup

    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var localVideos: LocalVideoStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThumbnailView(file: library.thumbnailFile(for: group), isRecording: group.isRecording, cornerRadius: 0)
                .overlay(alignment: .topLeading) {
                    RecordingPills(group: group, hasLocalCopy: hasLocalCopy, small: true)
                        .padding(RX.Space.s8)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.clock(group.startDate))
                    .rxFont(RX.tileTitle)
                    .foregroundStyle(RX.textPrimary)
                Text(group.isRecording ? "錄完才能下載" : RecordingText.lengthAndSize(group))
                    .rxFont(RX.caption)
                    .foregroundStyle(RX.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, RX.Space.s12)
            .padding(.vertical, RX.Space.s10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipShape(RoundedRectangle(cornerRadius: RX.Radius.tile, style: .continuous))
        .glass(.frost, cornerRadius: RX.Radius.tile)
        .contentShape(RoundedRectangle(cornerRadius: RX.Radius.tile, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(RecordingText.accessibility(group, hasLocalCopy: hasLocalCopy))
        .accessibilityHint(group.isRecording ? "查看詳情" : "查看詳情與下載")
    }

    private var hasLocalCopy: Bool {
        RecordingText.hasLocalCopy(group, in: localVideos)
    }
}

/// The newest finished segment, large: main lens with the other lens as a picture-in-picture.
struct LibraryHeroCard: View {
    let group: RecordingGroup

    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var localVideos: LocalVideoStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RX.Radius.hero, style: .continuous)
        let main = library.thumbnailFile(for: group)
        let inset = main == group.front ? group.rear : group.front
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .overlay {
                    ThumbnailView(file: main, isRecording: false, cornerRadius: 0, fills: true)
                }
                .overlay(alignment: .topTrailing) {
                    if let inset, !dynamicTypeSize.isAccessibilitySize {
                        ThumbnailView(file: inset, isRecording: false, cornerRadius: 10)
                            .frame(width: 96)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.7), lineWidth: 2))
                            .padding(RX.Space.s12)
                    }
                }
                .overlay(alignment: .bottom) {
                    if !dynamicTypeSize.isAccessibilitySize { strip }
                }
                .clipped()
            if dynamicTypeSize.isAccessibilitySize { strip }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("最新一段," + RecordingText.accessibility(group, hasLocalCopy: hasLocalCopy))
        .accessibilityHint("查看詳情與下載")
    }

    private var strip: some View {
        HStack(alignment: .center, spacing: RX.Space.s12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(RecordingText.dayTitle(group.startDate))・最新一段")
                    .rxFont(RX.caption)
                    .foregroundStyle(RX.textSecondary)
                Text(Format.clockSeconds(group.startDate))
                    .rxFont(RX.heroNumeral)
                    .foregroundStyle(RX.textPrimary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            RecordingPills(group: group, hasLocalCopy: hasLocalCopy, small: false, showsRecording: false)
        }
        .padding(.horizontal, RX.Space.s16)
        .padding(.vertical, RX.Space.s14)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(RX.mediaShade.opacity(0.62))
            }
        }
    }

    private var hasLocalCopy: Bool {
        RecordingText.hasLocalCopy(group, in: localVideos)
    }
}

/// 錄影中 / 鎖定 / 已下載 pills.
private struct RecordingPills: View {
    let group: RecordingGroup
    let hasLocalCopy: Bool
    let small: Bool
    var showsRecording = true

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RX.Space.s6) { pills }
            VStack(alignment: .leading, spacing: RX.Space.s4) { pills }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var pills: some View {
        if group.isRecording && showsRecording {
            StatusPill(text: "錄影中", tone: .recording, pulsing: true, small: small)
        }
        if group.isLocked {
            StatusPill(text: "鎖定", systemImage: "lock.fill", tone: .warn, small: small)
        }
        if hasLocalCopy {
            StatusPill(text: "已下載", tone: .ok, small: small)
        }
    }
}

/// Text shared by the tile, the hero card and VoiceOver.
enum RecordingText {
    static func hasLocalCopy(_ group: RecordingGroup, in store: LocalVideoStore) -> Bool {
        [group.front, group.rear].compactMap { $0 }.contains { store.contains(recordingNamed: $0.name) }
    }

    static func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return Format.shortDay(date)
    }

    /// Segment length from the file's end time; nil when the recorder clock makes it implausible.
    static func length(_ group: RecordingGroup) -> TimeInterval? {
        guard let file = group.front ?? group.rear else { return nil }
        let seconds = file.time.timeIntervalSince(group.startDate)
        return seconds > 0 && seconds < 3600 ? seconds : nil
    }

    /// `2:33・617 MB` (both lenses together).
    static func lengthAndSize(_ group: RecordingGroup) -> String {
        let total = (group.front?.size ?? 0) + (group.rear?.size ?? 0)
        let size = Format.bytes(total)
        guard let length = length(group) else { return size }
        return "\(Format.clipLength(length))・\(size)"
    }

    static func accessibility(_ group: RecordingGroup, hasLocalCopy: Bool) -> String {
        var parts = [Format.start(group.startDate)]
        if group.isRecording {
            parts.append("錄影中,錄完才能下載")
        } else {
            if let length = length(group) { parts.append("長 \(Format.spokenDuration(Int(length)))") }
            if let front = group.front { parts.append("前鏡頭 \(Format.bytes(front.size))") }
            if let rear = group.rear { parts.append("後鏡頭 \(Format.bytes(rear.size))") }
        }
        if hasLocalCopy { parts.append("已下載") }
        if group.isLocked { parts.append("鎖定") }
        return parts.joined(separator: ",")
    }
}

/// Thumbnail that asks the store for its image when it appears. Fixed 16:9 (or filling its frame with
/// `fills`), so layouts never jump. The store publishes nothing; the inner view observes only this file's slot.
struct ThumbnailView: View {
    let file: RecordingFile?
    let isRecording: Bool
    var cornerRadius: CGFloat = RX.Radius.thumbnail
    var fills = false

    @EnvironmentObject private var thumbnails: ThumbnailStore

    var body: some View {
        ThumbnailContent(file: file, isRecording: isRecording, cornerRadius: cornerRadius, fills: fills,
                         slot: thumbnails.slot(for: file?.name), store: thumbnails)
    }
}

private struct ThumbnailContent: View {
    let file: RecordingFile?
    let isRecording: Bool
    let cornerRadius: CGFloat
    let fills: Bool
    @ObservedObject var slot: ThumbnailSlot
    let store: ThumbnailStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// For a file still recording (never requested): the newest frame already cached on the phone.
    @State private var standIn: UIImage?

    private struct RequestKey: Hashable {
        let generation: Int
        let name: String?
    }

    var body: some View {
        let image = isRecording ? (slot.image ?? standIn) : slot.image
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            RX.placeholder
            if let image {
                // A recording segment shows a dimmed frame; its 錄影中 pill says the rest.
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .opacity(isRecording ? 0.6 : 1)
                    .transition(.opacity)
            } else if isRecording {
                // Plain placeholder until a cached frame is found.
            } else if file != nil, slot.failed {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(RX.textSecondary)
            } else {
                Image(systemName: "film")
                    .foregroundStyle(RX.textSecondary)
            }
        }
        .modifier(ThumbnailFrame(fills: fills))
        .clipShape(shape)
        .animation(RX.Motion.anim(.easeInOut(duration: RX.Motion.slow), reduce: reduceMotion), value: image != nil)
        .accessibilityHidden(true)
        .task(id: RequestKey(generation: slot.generation, name: file?.name)) {
            if let file, !isRecording { store.request(file) }
        }
        .task(id: isRecording) {
            // Disk only (no recorder request), so thumbnails still never ask for a file being recorded.
            if isRecording, slot.image == nil, standIn == nil {
                standIn = await RecentFrame.newestCachedThumbnail()
            }
        }
        .onDisappear {
            if let file { store.cancelRequest(file) }
        }
    }
}

private struct ThumbnailFrame: ViewModifier {
    let fills: Bool

    func body(content: Content) -> some View {
        if fills {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content.aspectRatio(16.0 / 9.0, contentMode: .fit)
        }
    }
}

/// Background from one recording's thumbnail (whatever the rows already loaded; it never requests).
struct ThumbnailBackdrop: View {
    let file: RecordingFile?

    @EnvironmentObject private var thumbnails: ThumbnailStore

    var body: some View {
        SlotBackdrop(slot: thumbnails.slot(for: file?.name))
    }
}

private struct SlotBackdrop: View {
    @ObservedObject var slot: ThumbnailSlot

    var body: some View {
        GlassBackdrop(image: slot.image).equatable()
    }
}

extension View {
    func glassBackdrop(thumbnailOf file: RecordingFile?) -> some View {
        background { ThumbnailBackdrop(file: file) }
    }
}
