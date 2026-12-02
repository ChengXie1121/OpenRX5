import RX5Kit
import SwiftUI

/// Status cards pinned above every screen: reconnecting, recorder busy, status read errors, active download.
/// Content scrolls underneath them; they are tinted glass.
struct StatusBanners: ViewModifier {
    var showsDownload: Bool

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var downloads: DownloadCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Height of the whole screen, to cap the banners at accessibility text sizes.
    @State private var screenHeight: CGFloat = 0

    /// Which banners exist. Animations are bound to this only, never to progress.
    private struct Presence: Equatable {
        var reconnecting: Bool
        var busy: Bool
        var note: Bool
        var download: Bool

        var count: Int { [reconnecting, busy, note, download].filter { $0 }.count }
    }

    func body(content: Content) -> some View {
        let download = showsDownload ? downloadProgress : nil
        let presence = Presence(reconnecting: app.isReconnecting, busy: app.recorderBusy,
                                note: app.statusNote != nil, download: download != nil)
        let large = dynamicTypeSize.isAccessibilitySize
        // At accessibility sizes nothing is truncated; the banners scroll instead (see `fitted`).
        let compact = presence.count > 2 && !large
        let banners = VStack(spacing: RX.Space.s8) {
                if app.isReconnecting {
                    BannerRow(tone: .warn, icon: .spinner, title: "連線中斷,重新連線中…",
                              detail: "恢復後畫面會自動回來。", compact: compact)
                        .transition(transition)
                }
                if app.recorderBusy {
                    BannerRow(tone: .warn, icon: .symbol("pause.circle.fill"), title: "記錄器在回放模式",
                              detail: "畫面和下載先暫停。按記錄器上的按鍵回到錄影。", compact: compact)
                        .transition(transition)
                }
                if let note = app.statusNote {
                    BannerRow(tone: .warn, icon: .symbol("exclamationmark.triangle.fill"), title: note, compact: compact)
                        .transition(transition)
                }
                if let download {
                    BannerRow(tone: .accent, icon: .symbol("arrow.down.circle.fill"), title: download.title,
                              compact: compact, value: Format.percent(download.fraction), fraction: download.fraction,
                              actionTitle: download.cancellable ? "取消" : nil, action: downloads.cancel)
                        .transition(transition)
                }
            }
            .padding(.horizontal, RX.Space.gutter)
            .padding(.top, presence.count > 0 ? RX.Space.s4 : 0)
            .padding(.bottom, presence.count > 0 ? RX.Space.s8 : 0)
            .animation(RX.Motion.anim(RX.Motion.smoothOut(RX.Motion.fast), reduce: reduceMotion), value: presence)
        return content
            .safeAreaInset(edge: .top, spacing: 0) {
                if large, presence.count > 0 {
                    fitted(banners)
                } else {
                    banners
                }
            }
            .background {
                if large {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { screenHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { screenHeight = $0 }
                    }
                }
            }
    }

    /// Accessibility sizes: the banners take their own height up to 40% of the screen, then scroll, so the
    /// screen's content always keeps room (the same pattern as the connect screen's buttons).
    private func fitted<Banners: View>(_ banners: Banners) -> some View {
        ViewThatFits(in: .vertical) {
            banners
            ScrollView { banners }
        }
        .frame(maxHeight: screenHeight > 0 ? screenHeight * 0.4 : nil)
    }

    private var transition: AnyTransition {
        let removal = AnyTransition.opacity.animation(.easeOut(duration: RX.Motion.quick))
        if reduceMotion {
            return .asymmetric(insertion: .opacity.animation(.easeOut(duration: RX.Motion.fast)), removal: removal)
        }
        let insertion = AnyTransition.move(edge: .top).combined(with: .opacity).animation(RX.Motion.smoothOut(RX.Motion.fast))
        return .asymmetric(insertion: insertion, removal: removal)
    }

    private var downloadProgress: (title: String, fraction: Double, cancellable: Bool)? {
        switch downloads.state {
        case .downloading(let name, let received, let total):
            let fraction = total > 0 ? Double(received) / Double(total) : 0
            return ("下載中 \(AppFiles.baseName(of: name))", fraction, true)
        case .remuxing(let name, let fraction):
            return ("轉成 MP4 \(AppFiles.baseName(of: name))", fraction, false)
        default:
            return nil
        }
    }
}

extension View {
    /// The detail screen passes `showsDownload: false` while it shows its own download in the card.
    func statusBanners(showsDownload: Bool = true) -> some View {
        modifier(StatusBanners(showsDownload: showsDownload))
    }
}

/// One tinted glass status card.
struct BannerRow: View {
    enum Tone {
        case warn, accent
    }

    enum Icon {
        case spinner
        case symbol(String)
    }

    let tone: Tone
    let icon: Icon
    let title: String
    var detail: String?
    var compact = false
    /// Trailing number (percent), read as the accessibility value.
    var value: String?
    /// Draws a 3pt meter along the bottom edge.
    var fraction: Double?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: RX.Space.s12) {
            HStack(spacing: RX.Space.s10) {
                switch icon {
                case .spinner:
                    ProgressView().tint(iconColor)
                case .symbol(let name):
                    Image(systemName: name)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .rxFont(RX.rowStrong)
                        .foregroundStyle(titleColor)
                        .lineLimit(compact ? 2 : nil)
                        .fixedSize(horizontal: false, vertical: !compact)
                    if let detail {
                        Text(detail)
                            .rxFont(RX.caption)
                            .foregroundStyle(detailColor)
                            .lineLimit(compact ? 1 : nil)
                            .fixedSize(horizontal: false, vertical: !compact)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    Text(value)
                        .rxFont(RX.rowValue)
                        .foregroundStyle(RX.textPrimary)
                        .contentTransition(.numericText())
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(value ?? "")

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(GlassButtonStyle(height: 36))
                    .fixedSize()
            }
        }
        .padding(.horizontal, RX.Space.s14)
        .padding(.vertical, RX.Space.s10)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if let fraction {
                MeterBar(fraction: fraction, tint: RX.accent, label: "下載進度", height: 3)
                    .padding(.horizontal, RX.Space.s16)
                    .padding(.bottom, 5)
                    .accessibilityHidden(true)
            }
        }
        .glass(.tinted(tone == .warn ? RX.warn : RX.accent), cornerRadius: RX.Radius.banner)
    }

    private var iconColor: Color { tone == .warn ? RX.warn : RX.accent }
    private var titleColor: Color { tone == .warn ? RX.warnText : RX.textPrimary }
    private var detailColor: Color { tone == .warn ? RX.warnBody : RX.textSecondary }
}

#Preview("Banners") {
    VStack(spacing: 8) {
        BannerRow(tone: .warn, icon: .spinner, title: "連線中斷,重新連線中…", detail: "恢復後畫面會自動回來。")
        BannerRow(tone: .warn, icon: .symbol("pause.circle.fill"), title: "記錄器在回放模式",
                  detail: "畫面和下載先暫停。按記錄器上的按鍵回到錄影。")
        BannerRow(tone: .accent, icon: .symbol("arrow.down.circle.fill"), title: "下載中 2026_1116_080736_020A",
                  value: "37%", fraction: 0.37, actionTitle: "取消", action: {})
        Spacer()
    }
    .padding(18)
    .glassBackdrop(nil)
}

/// Red warning at the top of the live and settings screens: recording is not confirmed after a change
/// (or an earlier change was cut short). The button runs only the recovery; it sends nothing when the
/// recorder is already recording.
struct RecordingNotResumedCard: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var recorder: RecorderStatus

    var body: some View {
        VStack(alignment: .leading, spacing: RX.Space.s8) {
            GlassNotice(text: "記錄器可能沒有在錄影。按下面的按鈕再試一次,或直接在記錄器上開始錄影。",
                        title: "記錄器沒有恢復錄影", tone: .danger)
            Button(recorder.writeStage == .resuming ? "恢復錄影中…" : "再試恢復錄影") {
                Task {
                    // Not blocked by downloads or playback mode: getting recording back always comes first.
                    await recorder.resumeRecording(client: app.client, blockedReason: nil)
                }
            }
            .buttonStyle(GlassButtonStyle(destructive: true, height: 44))
            .disabled(recorder.isWriting || app.isReconnecting)
        }
    }
}
