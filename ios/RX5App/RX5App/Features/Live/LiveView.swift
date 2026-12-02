import Combine
import RX5Kit
import SwiftUI
import UIKit

/// Shows the MJPEG stream from port 8192. The stream is only open while this tab is on screen,
/// the app is active and no download is running (the bandwidth belongs to the download).
final class LiveModel: ObservableObject {
    @Published private(set) var image: UIImage?
    @Published private(set) var streamNote: String?
    /// The page background: a live frame at most once a second, kept when the stream pauses.
    let backdrop = BackdropFrame()

    /// Runs until the calling task is cancelled; cancelling closes the connection.
    func run(endpoint: RX5Endpoint) async {
        let stream = MJPEGStream(endpoint: endpoint) { [self] error in
            let text = ErrorText.describe(error)
            Task { @MainActor in streamNote = "畫面中斷,重試中。\(text)" }
        }
        for await jpeg in stream.frames() {
            // Decode off the main thread; frames stay in order because each one is awaited.
            let frame = await Task.detached(priority: .userInitiated) { Self.decode(jpeg) }.value
            // A paused stream must not show a frame that finished decoding after `clear()`.
            guard !Task.isCancelled else { break }
            if let frame {
                image = frame
                streamNote = nil
                backdrop.offer(frame)
            }
        }
    }

    func clear() {
        image = nil
        streamNote = nil
    }

    private nonisolated static func decode(_ jpeg: Data) -> UIImage? {
        guard let image = UIImage(data: jpeg) else { return nil }
        return image.preparingForDisplay() ?? image
    }
}

/// The latest recorder image used behind the glass: at most once a second, shrunk and blurred once off
/// the main thread (`BackdropBlur`), so neither a full-size frame nor a live screen-sized blur is kept.
final class BackdropFrame: ObservableObject {
    @Published private(set) var image: UIImage?
    private var updatedAt = Date.distantPast
    private var isPreparing = false

    func offer(_ frame: UIImage) {
        let now = Date()
        guard !isPreparing, image == nil || now.timeIntervalSince(updatedAt) >= 1 else { return }
        updatedAt = now
        isPreparing = true
        Task {
            let prepared = await Task.detached(priority: .utility) { BackdropBlur.prepare(frame) }.value
            isPreparing = false
            if let prepared { image = prepared }
        }
    }
}

struct LiveView: View {
    let isTabSelected: Bool

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var downloads: DownloadCenter
    @EnvironmentObject private var recorder: RecorderStatus
    @EnvironmentObject private var chrome: TabBarChrome
    @Environment(\.scenePhase) private var scenePhase
    /// Held, not observed: only `LivePictureHost` redraws per frame, not this whole screen.
    @State private var model = LiveModel()
    @State private var settingsPath: [SettingsRoute] = []
    @State private var confirmingDisconnect = false

    /// The stream stays closed in playback mode too, as the banner says (畫面和下載先暫停).
    private var isRunning: Bool {
        isTabSelected && scenePhase == .active && !downloads.isBusy && !app.isReconnecting
    }

    var body: some View {
        NavigationStack(path: $settingsPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: RX.Space.s16) {
                    header
                    if recorder.recordingNotResumed { RecordingNotResumedCard() }
                    LivePictureHost(model: model, isRunning: isRunning, pause: pauseReason,
                                    isRecording: recorder.isRecording, mode: recorder.viewMode)
                    LiveModeBar(isRunning: isRunning)
                    LiveStats(isRunning: isRunning)
                }
                .padding(.horizontal, RX.Space.gutter)
                .padding(.top, RX.Space.s8)
                .padding(.bottom, RX.Space.s16)
            }
            .tabBarClearance()
            .glassBackdropFrame(model.backdrop)
            .hidesSystemBars()
            .statusBanners()
            .navigationDestination(for: SettingsRoute.self) { _ in
                SettingsView(backdrop: model.backdrop)
            }
            .confirmationDialog("中斷連線?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
                Button("中斷連線", role: .destructive, action: app.disconnect)
                Button("繼續下載", role: .cancel) {}
            } message: {
                Text("正在下載的影片會停止。")
            }
        }
        // The floating tab bar follows the path, so it always comes back once Settings is popped.
        .onAppear { chrome.setHidden(!settingsPath.isEmpty) }
        .onChange(of: settingsPath.isEmpty) { isEmpty in chrome.setHidden(!isEmpty) }
        // On the stack, not the root: the stream keeps running (and stays the backdrop) while Settings is pushed.
        // The stream restarts only with `isRunning`: a layout switch changes the picture on the same connection (W7).
        .task(id: isRunning) {
            if isRunning { await model.run(endpoint: app.endpoint) } else { model.clear() }
        }
        .task(id: isRunning) {
            if isRunning { await recorder.pollLive(client: app.client) }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RX.Space.s8) {
                ScreenTitle("即時")
                Spacer(minLength: RX.Space.s8)
                HStack(spacing: RX.Space.s8) {
                    connectionMenu
                    settingsLink
                }
                .glassControlGroup()
            }
            VStack(alignment: .leading, spacing: RX.Space.s8) {
                ScreenTitle("即時")
                HStack(spacing: RX.Space.s8) {
                    connectionMenu
                    Spacer(minLength: 0)
                    settingsLink
                }
                .glassControlGroup()
            }
        }
    }

    private var settingsLink: some View {
        NavigationLink(value: SettingsRoute()) {
            Image(systemName: "gearshape")
                .glassIconLabel()
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel("記錄器設定")
    }

    /// The status chip doubles as the way to disconnect.
    private var connectionMenu: some View {
        let state = connectionState
        return Menu {
            Button(role: .destructive, action: disconnectTapped) {
                Label("中斷連線", systemImage: "xmark.circle")
            }
            .disabled(recorder.isWriting) // the stop/resume flow must finish on this connection
        } label: {
            HStack(spacing: RX.Space.s8) {
                Circle()
                    .fill(state.dot)
                    .frame(width: 8, height: 8)
                Text(state.text)
                    .rxFont(RXFont(13, .semibold, .footnote))
                    .foregroundStyle(RX.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, RX.Space.s14)
            .frame(minHeight: 36)
            .glass(.control, in: Capsule())
            .frame(minHeight: RX.minTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(state.text)
        .accessibilityHint("開啟選單,可以中斷連線")
    }

    private var connectionState: (text: String, dot: Color) {
        if app.isReconnecting { return ("重新連線中", RX.warn) }
        if app.recorderBusy { return ("回放模式", RX.warn) }
        return ("RX5 已連線", RX.ok)
    }

    private var pauseReason: LivePicture.PauseReason {
        if downloads.isBusy { return .downloading }
        if app.isReconnecting { return .disconnected }
        return .other
    }

    private func disconnectTapped() {
        if downloads.isBusy {
            confirmingDisconnect = true
        } else {
            app.disconnect()
        }
    }
}

private struct BackdropFrameView: View {
    @ObservedObject var source: BackdropFrame

    var body: some View {
        GlassBackdrop(image: source.image, isPreblurred: true).equatable()
    }
}

/// The only view that observes the stream, so each frame redraws just the picture.
private struct LivePictureHost: View {
    @ObservedObject var model: LiveModel
    let isRunning: Bool
    let pause: LivePicture.PauseReason
    let isRecording: Bool?
    let mode: LiveViewMode?

    var body: some View {
        LivePicture(image: model.image, streamNote: model.streamNote, isRunning: isRunning,
                    pause: pause, isRecording: isRecording, mode: mode)
    }
}

extension View {
    /// Background from a slowly updated live frame (Live and Settings).
    func glassBackdropFrame(_ source: BackdropFrame) -> some View {
        background { BackdropFrameView(source: source) }
    }
}

// MARK: - Picture

/// The 16:9 video area: live frame, waiting, or paused with the reason. At accessibility text sizes
/// the words move below the picture (the fixed 16:9 box cannot grow), and only the icon stays inside.
struct LivePicture: View {
    enum PauseReason {
        case downloading, disconnected, other
    }

    let image: UIImage?
    let streamNote: String?
    let isRunning: Bool
    let pause: PauseReason
    var isRecording: Bool?
    var mode: LiveViewMode?

    private var isStacked: Bool { mode == .stacked && image != nil }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct Phase: Equatable {
        var hasImage: Bool
        var paused: Bool
        var stalled: Bool
    }

    var body: some View {
        let large = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: RX.Space.s12) {
            picture(large: large)
            if isStacked, let image {
                StackedRearPicture(frame: image)
            }
            if large, let caption {
                VStack(alignment: .leading, spacing: RX.Space.s4) {
                    Text(caption.title)
                        .rxFont(RX.rowStrong)
                        .foregroundStyle(RX.textPrimary)
                    if let detail = caption.detail {
                        Text(detail)
                            .rxFont(RX.meta)
                            .foregroundStyle(RX.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .animation(RX.Motion.anim(.easeInOut(duration: RX.Motion.fast), reduce: reduceMotion),
                   value: Phase(hasImage: image != nil, paused: !isRunning, stalled: streamNote != nil))
    }

    private func picture(large: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: RX.Radius.hero, style: .continuous)
        return ZStack {
            RX.videoBlack
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .overlay {
                        if isStacked { PiPInsetCover() }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if isStacked { CameraTag(text: "前鏡頭") }
                    }
                    .accessibilityLabel(imageLabel)
                    .transition(.opacity)
            } else if isRunning {
                VStack(spacing: RX.Space.s8) {
                    ProgressView()
                        .tint(.white)
                        .controlSize(.large)
                    if !large {
                        Text(streamNote ?? "等待畫面…")
                            .rxFont(RX.meta)
                            .foregroundStyle(.white.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .minimumScaleFactor(0.7)
                    }
                }
                .padding(RX.Space.s16)
                .accessibilityElement(children: .combine)
                .accessibilityHidden(large)
                .transition(.opacity)
            } else {
                VStack(spacing: RX.Space.s8) {
                    Image(systemName: pausedContent.symbol)
                        .font(.system(size: 34))
                        .foregroundStyle(.white.opacity(0.75))
                        .accessibilityHidden(true)
                    if !large {
                        Text(pausedContent.title)
                            .rxFont(RX.rowStrong)
                            .foregroundStyle(.white)
                        Text(pausedContent.detail)
                            .rxFont(RX.meta)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
                .padding(RX.Space.s16)
                .accessibilityElement(children: .combine)
                .accessibilityHidden(large)
                .transition(.opacity)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if image != nil, streamNote == nil, isRecording == true {
                StatusPill(text: "REC", tone: .recording, pulsing: true)
                    .accessibilityLabel("錄影中")
                    .padding(RX.Space.s12)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) {
            if image != nil, streamNote != nil {
                StatusPill(text: "重新連線中", systemImage: "wifi.exclamationmark", tone: .media)
                    .accessibilityLabel("畫面中斷,重新連線中,目前是最後一格畫面")
                    .padding(RX.Space.s12)
                    .transition(.opacity)
            }
        }
        .overlay {
            if image != nil, !large, let streamNote {
                GeometryReader { proxy in
                    Text(streamNote)
                        .rxFont(RX.caption)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, RX.Space.s12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(RX.mediaShade.opacity(0.7)))
                        .frame(maxWidth: proxy.size.width * 0.9)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, RX.Space.s12)
                }
            }
        }
    }

    private var imageLabel: String {
        guard let mode else { return "記錄器即時畫面" }
        if mode == .stacked { return "記錄器即時畫面,前鏡頭,左上角遮住" }
        return "記錄器即時畫面,\(mode.longLabel)"
    }

    /// Words shown under the picture at accessibility sizes.
    private var caption: (title: String, detail: String?)? {
        if image != nil {
            return streamNote.map { ($0, nil) }
        }
        if isRunning {
            return (streamNote ?? "等待畫面…", nil)
        }
        return (pausedContent.title, pausedContent.detail)
    }

    private var pausedContent: (symbol: String, title: String, detail: String) {
        switch pause {
        case .downloading: return ("pause.circle.fill", "下載中,畫面暫停", "頻寬讓給下載,下載完會自動恢復。")
        case .disconnected: return ("wifi.exclamationmark", "連線中斷", "重新連上後會自動恢復。")
        case .other: return ("pause.circle", "畫面已暫停", "切回這個分頁就會繼續。")
        }
    }
}

// MARK: - Stacked view (上前下後)

/// Covers the PiP inset (top-left quarter, `LiveLayout.insetRect`) on the front picture, since the rear
/// camera is shown enlarged below.
private struct PiPInsetCover: View {
    var body: some View {
        GeometryReader { proxy in
            RX.videoBlack
                .frame(width: proxy.size.width / 2, height: proxy.size.height / 2)
        }
        .accessibilityHidden(true)
    }
}

private struct CameraTag: View {
    let text: String

    var body: some View {
        StatusPill(text: text, tone: .media)
            .padding(RX.Space.s12)
            .accessibilityHidden(true)
    }
}

/// The rear camera cut out of the front-large frame and enlarged into its own 16:9 box.
private struct StackedRearPicture: View {
    let frame: UIImage

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RX.Radius.hero, style: .continuous)
        ZStack {
            RX.videoBlack
            if let inset = Self.crop(frame) {
                Image(uiImage: inset)
                    .resizable()
                    .scaledToFill()
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .overlay(alignment: .bottomLeading) { CameraTag(text: "後鏡頭") }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("記錄器即時畫面,後鏡頭,從子母畫面放大")
    }

    /// Crops the inset in pixel coordinates of the decoded frame (640×360 on the RX5).
    static func crop(_ frame: UIImage) -> UIImage? {
        guard let cg = frame.cgImage else { return nil }
        let rect = LiveLayout.insetRect(frameWidth: cg.width, frameHeight: cg.height)
        guard let cropped = cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: cropped, scale: frame.scale, orientation: frame.imageOrientation)
    }
}

// MARK: - Readouts

/// 這段已錄 / 記憶卡 cards and the 畫面配置 / 還能錄 rows (read-only status, see `RecorderStatus`).
private struct LiveStats: View {
    let isRunning: Bool

    @EnvironmentObject private var recorder: RecorderStatus
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: RX.Space.s16) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: RX.Space.s12) {
                    segmentCard
                    cardSpaceCard
                }
            } else {
                // Both cards take the taller one's height (a grid row in the artboard).
                HStack(alignment: .top, spacing: RX.Space.s12) {
                    segmentCard
                    cardSpaceCard
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            GlassCard(padding: EdgeInsets(top: RX.Space.s4, leading: RX.Space.s16, bottom: RX.Space.s4, trailing: RX.Space.s16)) {
                VStack(spacing: 0) {
                    InfoRow(title: "畫面配置", value: recorder.viewMode?.longLabel ?? "—")
                    InfoRow(title: "還能錄", value: recorder.remainingSeconds.map(Format.recordable) ?? "—", isLast: true)
                }
            }
            if let note = recorder.liveNote {
                Text(note)
                    .rxFont(RX.caption)
                    .foregroundStyle(RX.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, RX.Space.s4)
            }
        }
    }

    @ViewBuilder
    private var segmentCard: some View {
        // Only ticks while the recorder says it is recording; a stopped recorder returns 0 or a stale value.
        if isRunning, recorder.isRecording == true, let segment = recorder.segment, segment.seconds > 0 {
            TimelineView(.periodic(from: segment.readAt, by: 1)) { context in
                segmentContent(at: context.date)
            }
        } else {
            segmentContent(at: recorder.segment?.readAt ?? Date())
        }
    }

    private func segmentContent(at date: Date) -> some View {
        let loop = recorder.readout.loopSeconds
        let recording = recorder.isRecording
        var elapsed: Int?
        if recording != false, let segment = recorder.segment {
            var seconds = segment.seconds
            if recording == true {
                // Counts up locally between reads; a new segment starts every loop length.
                seconds += max(0, Int(date.timeIntervalSince(segment.readAt)))
            }
            if let loop, loop > 0 { seconds %= loop }
            elapsed = seconds
        }
        return StatCard(label: "這段已錄",
                        value: elapsed.map(Format.minutesSeconds) ?? "—",
                        unit: nil,
                        fraction: elapsed.flatMap { value in loop.map { Double(value) / Double($0) } },
                        accessibilityValue: elapsed.map(Format.spokenDuration)
                            ?? (recording == false ? "沒有在錄影" : "讀不到"))
    }

    private var cardSpaceCard: some View {
        let parts = recorder.freeBytes.map(Format.gigabytesParts)
        // Total capacity has no read command, so there is no used-space bar.
        return StatCard(label: "記憶卡",
                        value: parts?.number ?? "—",
                        unit: parts.map { " \($0.unit) 可用" },
                        fraction: nil,
                        accessibilityValue: recorder.freeBytes.map { "\(Format.bytes($0)) 可用" } ?? "讀不到")
    }
}

private struct StatCard: View {
    let label: String
    let value: String
    let unit: String?
    let fraction: Double?
    let accessibilityValue: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: RX.Space.s8) {
                Text(label)
                    .rxFont(RX.meta)
                    .foregroundStyle(RX.textSecondary)
                (Text(value).font(RX.statNumeral.font(at: dynamicTypeSize))
                    + Text(unit ?? "").font(RX.statUnit.font(at: dynamicTypeSize)).foregroundColor(RX.textSecondary))
                    .tracking(-0.4)
                    .foregroundStyle(RX.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
                if let fraction {
                    MeterBar(fraction: fraction, label: label)
                        .accessibilityHidden(true)
                }
            }
            // Fills the row so both cards end at the same line.
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValue)
    }
}

private struct InfoRow: View {
    let title: String
    let value: String
    var isLast = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: RX.Space.s12) {
            Text(title)
                .rxFont(RX.row)
                .foregroundStyle(RX.textPrimary)
            Spacer(minLength: RX.Space.s8)
            Text(value)
                .rxFont(RX.rowValue)
                .foregroundStyle(RX.textSecondary)
                .multilineTextAlignment(.trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, RX.Space.s14)
        .frame(minHeight: 52)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(RX.divider).frame(height: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Picture states") {
    VStack(spacing: 16) {
        LivePicture(image: nil, streamNote: nil, isRunning: true, pause: .other)
        LivePicture(image: nil, streamNote: nil, isRunning: false, pause: .downloading)
        LivePicture(image: nil, streamNote: nil, isRunning: false, pause: .disconnected)
    }
    .padding(18)
    .glassBackdrop(nil)
}
