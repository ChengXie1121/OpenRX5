import RX5Kit
import SwiftUI

struct RecordingDetailView: View {
    let groupID: String

    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var downloads: DownloadCenter
    @State private var chosenLens: Lens?

    var body: some View {
        let group = library.group(id: groupID)
        let lens = group.map(effectiveLens)
        let file = group.flatMap { group in lens.flatMap { self.file(of: group, $0) } }
        ScrollView {
            Group {
                if let group, let lens {
                    detail(group: group, lens: lens, file: file)
                } else {
                    StateView(icon: .symbol("questionmark.folder"), title: "這組影片已經不在記錄器上",
                              message: "可能被循環錄影蓋掉了。回到清單,下拉重新整理。")
                }
            }
            .padding(.horizontal, RX.Space.gutter)
            .padding(.bottom, RX.Space.s16)
        }
        .tabBarClearance()
        .glassBackdrop(thumbnailOf: file)
        .hidesSystemBars()
        .statusBanners(showsDownload: !isDownloadingThisGroup(group))
        .backButtonHeader("返回影片")
    }

    /// The download card shows progress only for its own files; a download of another group keeps the
    /// global banner (with 取消) visible here.
    private func isDownloadingThisGroup(_ group: RecordingGroup?) -> Bool {
        guard let group, let active = downloads.activeName else { return false }
        return active == group.front?.name || active == group.rear?.name
    }

    private func detail(group: RecordingGroup, lens: Lens, file: RecordingFile?) -> some View {
        let otherLens: Lens? = group.front != nil && group.rear != nil ? (lens == .front ? .rear : .front) : nil
        return VStack(alignment: .leading, spacing: RX.Space.s16) {
            DetailHero(group: group, file: file, lens: lens)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Format.shortDay(group.startDate))・\(lens.label)鏡頭")
                    .rxFont(RX.meta)
                    .foregroundStyle(RX.textSecondary)
                ScreenTitle(Format.clockSeconds(group.startDate), token: RX.detailTitle)
                    .accessibilityLabel(Format.start(group.startDate))
            }
            if let file {
                DownloadPanel(file: file, isRecording: group.isRecording, lens: lens, otherLens: otherLens) {
                    chosenLens = otherLens
                }
            }
            if otherLens == nil {
                Text("只有\(lens.label)鏡頭的檔案")
                    .rxFont(RX.meta)
                    .foregroundStyle(RX.textSecondary)
            }
            DetailInfo(group: group, file: file)
        }
    }

    private func effectiveLens(_ group: RecordingGroup) -> Lens {
        if let chosenLens, file(of: group, chosenLens) != nil { return chosenLens }
        return group.front != nil ? .front : .rear
    }

    private func file(of group: RecordingGroup, _ lens: Lens) -> RecordingFile? {
        lens == .front ? group.front : group.rear
    }
}

/// 16:9 thumbnail with pills, and a play button once the file is on the phone.
private struct DetailHero: View {
    let group: RecordingGroup
    let file: RecordingFile?
    let lens: Lens

    @EnvironmentObject private var localVideos: LocalVideoStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RX.Radius.hero, style: .continuous)
        ZStack {
            ThumbnailView(file: file, isRecording: group.isRecording, cornerRadius: 0)
                .id(file?.name)
                .transition(.opacity)
        }
        .animation(RX.Motion.anim(.easeInOut(duration: RX.Motion.quick), reduce: reduceMotion), value: file?.name)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .overlay(alignment: .topLeading) {
            HStack(spacing: RX.Space.s6) {
                if group.isRecording {
                    StatusPill(text: "錄影中", tone: .recording, pulsing: true)
                } else {
                    StatusPill(text: "\(lens.label)鏡頭")
                }
                if group.isLocked {
                    StatusPill(text: "鎖定", systemImage: "lock.fill", tone: .warn)
                }
            }
            .padding(RX.Space.s12)
        }
        .overlay {
            if let file, let video = localVideos.video(forRecordingNamed: file.name) {
                NavigationLink(value: PlayerRoute(baseName: video.id)) {
                    PlayDisc()
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityLabel("播放")
            }
        }
    }
}

/// 64pt glass play button over media.
struct PlayDisc: View {
    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(.white)
            .offset(x: 2)
            .frame(width: 64, height: 64)
            .background {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().fill(Color.white.opacity(0.18))
                }
            }
            .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
            .contentShape(Circle())
    }
}

/// Start, end and size, plus the file name.
private struct DetailInfo: View {
    let group: RecordingGroup
    let file: RecordingFile?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RX.Space.s12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: RX.Space.s16))
        GlassCard {
            VStack(alignment: .leading, spacing: RX.Space.s12) {
                layout {
                    InfoReadout(label: "開始", value: Format.clockSeconds(group.startDate))
                    InfoReadout(label: "結束", value: group.isRecording ? "錄影中" : (file.map { Format.clockSeconds($0.time) } ?? "—"))
                    InfoReadout(label: "大小", value: group.isRecording ? "寫入中" : (file.map { Format.bytes($0.size) } ?? "—"))
                }
                Text(Format.day(group.startDate))
                    .rxFont(RX.meta)
                    .foregroundStyle(RX.textSecondary)
                if let file {
                    Text(file.name)
                        .font(.footnote.monospaced())
                        .foregroundStyle(RX.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

/// Label over value, used in the info cards.
struct InfoReadout: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .rxFont(RX.caption)
                .foregroundStyle(RX.textSecondary)
            Text(value)
                .rxFont(RXFont(17, .semibold, .headline, monoDigits: true))
                .foregroundStyle(RX.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Measured download speed: an average over samples at least a second apart.
private struct SpeedMeter: Equatable {
    var sampleBytes: Int64 = 0
    var sampleTime: Date?
    var bytesPerSecond: Double?

    mutating func add(_ bytes: Int64?, at now: Date) {
        guard let bytes else {
            self = SpeedMeter()
            return
        }
        guard let sampleTime, bytes >= sampleBytes else {
            sampleBytes = bytes
            self.sampleTime = now
            return
        }
        let interval = now.timeIntervalSince(sampleTime)
        guard interval >= 1 else { return }
        let rate = Double(bytes - sampleBytes) / interval
        bytesPerSecond = bytesPerSecond.map { $0 * 0.6 + rate * 0.4 } ?? rate
        sampleBytes = bytes
        self.sampleTime = now
    }
}

/// Download card, the action row below it (other lens, cancel) and its note, for one file.
private struct DownloadPanel: View {
    let file: RecordingFile
    let isRecording: Bool
    let lens: Lens
    let otherLens: Lens?
    let switchLens: () -> Void

    @EnvironmentObject private var downloads: DownloadCenter
    @EnvironmentObject private var localVideos: LocalVideoStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var speed = SpeedMeter()

    /// State kind only (no byte counts), so animations never follow progress.
    private enum Kind: Hashable {
        case downloaded, recording, ready, partial, downloading, remuxing, failed, busyElsewhere
    }

    var body: some View {
        let kind = self.kind
        VStack(alignment: .leading, spacing: RX.Space.s12) {
            GlassCard(kind == .failed ? .tinted(RX.danger) : .frost, cornerRadius: 26, padding: RX.Space.s20) {
                VStack(alignment: .leading, spacing: RX.Space.s16) {
                    content(kind)
                }
            }
            actions(kind)
            if kind == .downloading {
                note("已下載的部分會保留,之後可以繼續。")
            }
        }
        .animation(RX.Motion.anim(.easeInOut(duration: RX.Motion.fast), reduce: reduceMotion), value: kind)
        .onChange(of: kind) { newKind in
            if newKind == .downloaded, downloads.state == .finished(name: file.name) {
                Haptics.success()
                Announce.say("下載完成,可以播放")
            } else if newKind == .failed {
                Announce.say("下載沒有完成")
            }
        }
        .onChange(of: receivedBytes) { bytes in
            speed.add(bytes, at: Date())
        }
    }

    private var partialBytes: Int64 {
        AppFiles.partialBytes(forRecordingNamed: file.name)
    }

    /// Bytes received for this file while it downloads, else nil.
    private var receivedBytes: Int64? {
        if case .downloading(let name, let received, _) = downloads.state, name == file.name { return received }
        return nil
    }

    private var kind: Kind {
        if localVideos.video(forRecordingNamed: file.name) != nil { return .downloaded }
        if isRecording { return .recording }
        switch downloads.state {
        case .downloading(let name, _, _) where name == file.name: return .downloading
        case .remuxing(let name, _) where name == file.name: return .remuxing
        case .failed(let name, _) where name == file.name: return .failed
        default:
            if downloads.isBusy { return .busyElsewhere }
            return partialBytes > 0 ? .partial : .ready
        }
    }

    // MARK: card

    @ViewBuilder
    private func content(_ kind: Kind) -> some View {
        switch kind {
        case .downloaded:
            if let video = localVideos.video(forRecordingNamed: file.name) {
                HStack(spacing: RX.Space.s10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(RX.okText)
                        .transition(checkTransition)
                    Text("已存在手機 · \(Format.bytes(video.size))")
                        .rxFont(RX.stateTitle)
                        .foregroundStyle(RX.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                NavigationLink(value: PlayerRoute(baseName: video.id)) {
                    Label("播放", systemImage: "play.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        case .recording:
            metaText("這段還在錄,檔案還在變大,錄完才能下載。")
            Button {} label: { Text("下載\(lens.label)鏡頭") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(true)
        case .ready:
            VStack(alignment: .leading, spacing: RX.Space.s6) {
                Text("\(lens.label)鏡頭・\(Format.bytes(file.size))")
                    .rxFont(RX.cardTitle)
                    .foregroundStyle(RX.textPrimary)
                metaText("大約 \(estimatedMinutes) 分鐘。下載時請讓 RX5 留在前景,即時畫面會暫停。")
            }
            .accessibilityElement(children: .combine)
            downloadButton(title: "下載\(lens.label)鏡頭")
        case .partial:
            let partial = partialBytes
            ringRow(fraction: Double(partial) / Double(max(file.size, 1)), tint: RX.textSecondary,
                    title: "下載到一半",
                    lines: ["已下載 \(Format.bytes(partial)) / \(Format.bytes(file.size))"])
            downloadButton(title: "繼續下載\(lens.label)鏡頭")
        case .downloading:
            downloadingContent
        case .remuxing:
            if case .remuxing(_, let fraction) = downloads.state {
                ringRow(fraction: fraction, tint: RX.accent, title: "轉成 MP4", lines: ["快好了,轉完就能播放。"])
            }
        case .failed:
            failedContent
        case .busyElsewhere:
            metaText("正在下載另一個檔案。記錄器一次只能傳一個,等它完成再下載這個。")
            Button {} label: { Label("下載\(lens.label)鏡頭", systemImage: "arrow.down.circle.fill") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(true)
        }
    }

    @ViewBuilder
    private var downloadingContent: some View {
        if case .downloading(_, let received, let total) = downloads.state {
            let fraction = total > 0 ? Double(received) / Double(total) : 0
            ringRow(fraction: fraction, tint: RX.accent, title: "下載中",
                    lines: [bytesLine(received: received, total: total), Format.remaining(total - received)])
        }
    }

    /// `87.9 / 237 MB・1.2 MB/s` (speed once it has been measured).
    private func bytesLine(received: Int64, total: Int64) -> String {
        let bytes = "\(Format.bytes(received)) / \(Format.bytes(total))"
        guard let rate = speed.bytesPerSecond, rate > 0 else { return bytes }
        return "\(bytes)・\(Format.speed(rate))"
    }

    @ViewBuilder
    private var failedContent: some View {
        if case .failed(_, let message) = downloads.state {
            VStack(alignment: .leading, spacing: RX.Space.s8) {
                Label {
                    Text("下載沒有完成")
                        .rxFont(RX.stateTitle)
                        .foregroundStyle(RX.dangerText)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(RX.dangerText)
                }
                Text(message)
                    .rxFont(RX.row)
                    .foregroundStyle(RX.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            downloadButton(title: partialBytes > 0 ? "繼續下載\(lens.label)鏡頭" : "重新下載\(lens.label)鏡頭")
        }
    }

    /// 96pt ring with a title and up to two lines beside it (stacked at accessibility sizes).
    private func ringRow(fraction: Double, tint: Color, title: String, lines: [String]) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RX.Space.s12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 18))
        return layout {
            ProgressRing(fraction: fraction, tint: tint)
            VStack(alignment: .leading, spacing: RX.Space.s6) {
                Text(title)
                    .rxFont(RX.stateTitle)
                    .foregroundStyle(RX.textPrimary)
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .rxFont(RX.meta)
                        .foregroundStyle(RX.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(([Format.percent(fraction)] + lines).joined(separator: ","))
    }

    // MARK: actions

    @ViewBuilder
    private func actions(_ kind: Kind) -> some View {
        let showsCancel = kind == .downloading
        if otherLens != nil || showsCancel {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: RX.Space.s12))
                : AnyLayout(HStackLayout(spacing: RX.Space.s12))
            layout {
                if let otherLens {
                    Button(action: switchLens) {
                        Text("改看\(otherLens.label)鏡頭")
                    }
                    .buttonStyle(GlassButtonStyle())
                }
                if showsCancel {
                    Button(role: .destructive, action: downloads.cancel) {
                        Text("取消下載")
                    }
                    .buttonStyle(GlassButtonStyle(destructive: true))
                }
            }
        }
    }

    private func downloadButton(title: String) -> some View {
        Button(action: startDownload) {
            Label(title, systemImage: "arrow.down.circle.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
    }

    private func metaText(_ text: String) -> some View {
        Text(text)
            .rxFont(RX.meta)
            .foregroundStyle(RX.textSecondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .rxFont(RX.meta)
            .foregroundStyle(RX.textSecondary)
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }

    /// ceil(size / 1.2 MB/s / 60), at least 1.
    private var estimatedMinutes: Int {
        max(1, Int((Double(file.size) / Format.estimatedBytesPerSecond / 60).rounded(.up)))
    }

    private var checkTransition: AnyTransition {
        reduceMotion ? .identity : AnyTransition.scale(scale: 0.8).combined(with: .opacity).animation(RX.Motion.bounce(0.5))
    }

    private func startDownload() {
        downloads.dismissResult()
        downloads.start(file)
    }
}

#Preview("Detail (missing group)") {
    let app = AppModel()
    return NavigationStack {
        RecordingDetailView(groupID: "preview")
    }
    .environmentObject(app)
    .environmentObject(app.library)
    .environmentObject(app.downloads)
    .environmentObject(app.thumbnails)
    .environmentObject(app.localVideos)
}
