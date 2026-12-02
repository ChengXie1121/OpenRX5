import RX5Kit
import SwiftUI

private struct DownloadRoute: Hashable {
    let id: String
}

struct DownloadsView: View {
    @Binding var selection: MainTab

    @EnvironmentObject private var localVideos: LocalVideoStore
    @State private var path: [DownloadRoute] = []
    @State private var pendingDelete: LocalVideo?
    @State private var deleteError: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                VStack(alignment: .leading, spacing: RX.Space.s4) {
                    ScreenTitle("已下載")
                    Text("存在 RX5 裡,不會自動進「照片」")
                        .rxFont(RX.meta)
                        .foregroundStyle(RX.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .rxListRow(top: RX.Space.s8, bottom: RX.Space.s8)
                if let error = localVideos.errorMessage ?? deleteError {
                    GlassNotice(text: error, tone: .danger)
                        .rxListRow()
                }
                if localVideos.videos.isEmpty {
                    StateView(icon: .symbol("arrow.down.to.line"), title: "還沒有下載的影片",
                              message: "到「影片」挑一段下載,下載好的會放在這裡。",
                              actionTitle: "前往影片", action: goToLibrary)
                        .rxListRow()
                } else {
                    ForEach(Array(localVideos.videos.enumerated()), id: \.element.id) { index, video in
                        Group {
                            if index == 0 {
                                LocalVideoHeroCard(video: video) { open(video) }
                            } else {
                                Button {
                                    open(video)
                                } label: {
                                    LocalVideoRow(video: video)
                                }
                                .buttonStyle(CardButtonStyle())
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                pendingDelete = video
                            } label: {
                                Label("刪除", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                pendingDelete = video
                            } label: {
                                Label("刪除本機檔", systemImage: "trash")
                            }
                        }
                        .rxListRow()
                    }
                    Text("共 \(localVideos.videos.count) 部 · \(Format.bytes(totalSize))。點進去可以播放、存到照片或刪除。")
                        .rxFont(RX.caption)
                        .foregroundStyle(RX.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .rxListRow(top: RX.Space.s12, bottom: RX.Space.s16)
                }
            }
            .rxList()
            .tabBarClearance()
            .glassBackdrop(localVideo: localVideos.videos.first)
            .hidesSystemBars()
            .navigationDestination(for: DownloadRoute.self) { route in
                LocalVideoDestination(id: route.id)
            }
            .onAppear(perform: localVideos.reload)
            .refreshable { localVideos.reload() }
            .confirmationDialog(
                "刪除這個本機影片?",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { video in
                Button("刪除本機檔", role: .destructive) {
                    deleteError = localVideos.delete(video)
                }
                Button("保留", role: .cancel) {}
            } message: { video in
                Text("\(video.title) 的手機複本會被刪除,記錄器上的原始檔不受影響。已經存到「照片」的不會被刪。")
            }
            .statusBanners()
        }
    }

    private var totalSize: Int64 {
        localVideos.videos.reduce(0) { $0 + $1.size }
    }

    private func open(_ video: LocalVideo) {
        path.append(DownloadRoute(id: video.id))
    }

    private func goToLibrary() {
        selection = .library
    }
}

/// Looks the video up again, so a route to a deleted file shows a state instead of a broken player.
/// Used by the downloaded list and by the play buttons on the recording detail screen.
struct LocalVideoDestination: View {
    let id: String

    @EnvironmentObject private var localVideos: LocalVideoStore

    var body: some View {
        if let video = localVideos.videos.first(where: { $0.id == id }) {
            PlayerScreen(video: video)
        } else {
            ScrollView {
                StateView(icon: .symbol("questionmark.folder"), title: "這部影片已經不在手機裡",
                          message: "可能已經刪除了。回到「已下載」看目前的影片。")
                    .padding(.horizontal, RX.Space.gutter)
            }
            .glassBackdrop(nil)
            .hidesSystemBars()
            .backButtonHeader("返回")
        }
    }
}

/// The newest download, large: first frame with a play button, its length and size, and 存到照片.
private struct LocalVideoHeroCard: View {
    let video: LocalVideo
    let open: () -> Void

    @StateObject private var saver = PhotoSaveTask()
    @ObservedObject private var saved = SavedToPhotos.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RX.Space.s12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RX.Space.s12))
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) {
                LocalThumbnail(video: video, cornerRadius: 0)
                    .overlay { PlayDisc() }
                    .overlay(alignment: .topLeading) {
                        if let lens = video.lens {
                            StatusPill(text: "\(lens.label)鏡頭")
                                .padding(RX.Space.s12)
                        }
                    }
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityLabel("播放 \(LocalVideoText.accessibility(video))")

            VStack(alignment: .leading, spacing: RX.Space.s10) {
                layout {
                    LocalMediaReader(video: video) { info in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalVideoText.title(video))
                                .rxFont(RX.cardTitle)
                                .foregroundStyle(RX.textPrimary)
                            Text(LocalVideoText.meta(video, info: info))
                                .rxFont(RX.meta)
                                .foregroundStyle(RX.textSecondary)
                            // The fresh result line below already says it right after a save.
                            if saved.contains(video), saver.result != .saved {
                                Text("已存到照片")
                                    .rxFont(RX.meta)
                                    .foregroundStyle(RX.okText)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                    Button {
                        saver.save(video)
                    } label: {
                        SaveToPhotosLabel(isSaving: saver.isSaving)
                    }
                    .buttonStyle(PrimaryButtonStyle(showsActive: saver.isSaving, compact: true))
                    .disabled(saver.isSaving)
                }
                if let result = saver.result {
                    PhotoSaveResultView(result: result)
                }
            }
            .padding(.horizontal, RX.Space.s16)
            .padding(.vertical, RX.Space.s14)
        }
        .clipShape(RoundedRectangle(cornerRadius: RX.Radius.hero, style: .continuous))
        .glass(.card, cornerRadius: RX.Radius.hero)
        .animation(RX.Motion.anim(RX.Motion.iconSwap, reduce: reduceMotion), value: saver.result)
        .announcesPhotoSave(saver.result)
    }
}

/// Older downloads: first frame with a lens badge, title, length and size.
private struct LocalVideoRow: View {
    let video: LocalVideo

    @ObservedObject private var saved = SavedToPhotos.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RX.Space.s10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RX.Space.s14))
        LocalMediaReader(video: video) { info in
            layout {
                LocalThumbnail(video: video)
                    .frame(width: stacked ? nil : 120)
                    .overlay(alignment: .bottomLeading) {
                        if let lens = video.lens {
                            Text(lens.label)
                                .rxFont(RX.pillSmall)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .frame(minHeight: 20)
                                .background(Capsule().fill(RX.mediaShade.opacity(0.6)))
                                .padding(RX.Space.s6)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalVideoText.title(video))
                        .rxFont(RX.tileTitle)
                        .foregroundStyle(RX.textPrimary)
                    // Artboard: a saved video shows its status in place of length and size.
                    if isSaved {
                        Text("已存到照片")
                            .rxFont(RX.meta)
                            .foregroundStyle(RX.okText)
                    } else {
                        Text(LocalVideoText.meta(video, info: info))
                            .rxFont(RX.meta)
                            .foregroundStyle(RX.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(RX.Space.s12)
            .glass(.card, cornerRadius: RX.Radius.card)
            .contentShape(RoundedRectangle(cornerRadius: RX.Radius.card, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LocalVideoText.accessibility(video, info: info) + (isSaved ? ",已存到照片" : ""))
        }
    }

    private var isSaved: Bool { saved.contains(video) }
}

enum LocalVideoText {
    /// `今天 08:07:36`, or the file name when it is not a recorder name.
    static func title(_ video: LocalVideo) -> String {
        video.start.map(Format.relativeDayClock) ?? video.baseName
    }

    /// `1 分 02 秒・93.1 MB` (size alone until the length is read).
    static func meta(_ video: LocalVideo, info: LocalMediaInfo?) -> String {
        let size = Format.bytes(video.size)
        guard let duration = info?.duration, duration > 0 else { return size }
        return "\(Format.videoLength(duration))・\(size)"
    }

    static func accessibility(_ video: LocalVideo, info: LocalMediaInfo? = nil) -> String {
        var parts = [video.title]
        if let lens = video.lens { parts.append("\(lens.label)鏡頭") }
        if let duration = info?.duration, duration > 0 { parts.append("長 \(Format.spokenDuration(Int(duration.rounded())))") }
        parts.append(Format.bytes(video.size))
        return parts.joined(separator: ",")
    }
}

#Preview("Downloads") {
    let app = AppModel()
    return DownloadsView(selection: .constant(.downloads))
        .environmentObject(app)
        .environmentObject(app.downloads)
        .environmentObject(app.localVideos)
}
