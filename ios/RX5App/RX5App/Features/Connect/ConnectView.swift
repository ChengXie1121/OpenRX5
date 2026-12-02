import SwiftUI
import UIKit

struct ConnectView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Which button started the current attempt, so its own spinner shows (view state only).
    @State private var lastPath = ConnectPath.join
    /// The last thumbnail cached on the phone, as the blurred background (read from disk only).
    @State private var backdrop: UIImage?

    enum ConnectPath {
        case join, direct
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: RX.Space.s14) {
                        ConnectStatusRing(mode: ringMode)
                        Text("RX5")
                            .rxFont(RX.brand)
                            .tracking(-0.8)
                            .foregroundStyle(RX.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        Text("連上記錄器的 Wi-Fi,\n就能看即時畫面、下載影片。")
                            .rxFont(RXFont(15, .regular, .subheadline))
                            .foregroundStyle(RX.textSoft)
                            .multilineTextAlignment(.center)
                            .lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 40)
                    if let failure = app.failure {
                        ConnectFailureCard(failure: failure)
                            .transition(failureTransition)
                    }
                    ManualStepsCard()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, RX.Space.s16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .animation(RX.Motion.anim(RX.Motion.smoothOut(RX.Motion.fast), reduce: reduceMotion), value: app.failure)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actionBar(maxHeight: proxy.size.height / 2)
            }
        }
        .glassBackdrop(backdrop)
        .disabled(app.phase == .joiningWiFi)
        .task {
            backdrop = await RecentFrame.newestCachedThumbnail()
        }
        .onChange(of: app.failure) { failure in
            if let failure {
                Haptics.error()
                Announce.say("\(failure.title)。\(failure.message)")
            }
        }
        .onChange(of: app.phase) { phase in
            // The button label shows the progress; VoiceOver hears it here (one source of status text).
            if let statusText = Self.statusText(for: phase) { Announce.say(statusText) }
        }
    }

    // MARK: bottom actions

    /// Bottom actions sized to their content; only at accessibility text sizes are they capped at half
    /// the screen and scrollable.
    @ViewBuilder
    private func actionBar(maxHeight: CGFloat) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView { actionBarContent }
                    .frame(maxHeight: maxHeight)
            } else {
                actionBarContent
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            // The artboard has no layer here: the buttons sit on the blurred frame. Only a light fade (capped
            // at the backdrop's own scrim strength) so steps scrolled under the hint line stay legible; at
            // accessibility sizes, where the steps routinely scroll under, a light frosted layer instead.
            if dynamicTypeSize.isAccessibilitySize {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                LinearGradient(colors: [RX.scrim.opacity(0), RX.scrim.opacity(0.5)],
                               startPoint: .top, endPoint: .init(x: 0.5, y: 0.35))
                    .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    private var actionBarContent: some View {
        VStack(spacing: RX.Space.s12) {
            Text("自動加入 SNJRX 開頭的 Wi-Fi,iOS 詢問時選「加入」。")
                .rxFont(RXFont(13, .regular, .footnote))
                .foregroundStyle(RX.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: joinTapped) {
                primaryLabel
            }
            .buttonStyle(PrimaryButtonStyle(showsActive: app.isWorking && lastPath == .join))
            .disabled(app.isWorking)
            Button(action: connectTapped) {
                secondaryLabel
            }
            .buttonStyle(GlassButtonStyle())
            .disabled(app.isWorking)
        }
        .padding(.horizontal, 20)
        .padding(.top, RX.Space.s16)
        .padding(.bottom, RX.Space.s12)
        .frame(maxWidth: 520)
    }

    @ViewBuilder
    private var primaryLabel: some View {
        if app.phase == .joiningWiFi {
            HStack(spacing: RX.Space.s8) {
                ProgressView().tint(RX.onAccent)
                Text("加入 Wi-Fi 中…")
            }
        } else if app.phase == .connecting && lastPath == .join {
            HStack(spacing: RX.Space.s8) {
                ProgressView().tint(RX.onAccent)
                Text("確認記錄器中…")
            }
        } else {
            Label("一鍵連線", systemImage: "wifi")
        }
    }

    @ViewBuilder
    private var secondaryLabel: some View {
        if app.phase == .connecting && lastPath == .direct {
            HStack(spacing: RX.Space.s8) {
                ProgressView().tint(RX.textPrimary)
                Text("連線中…")
            }
        } else {
            Text("已經在設定連好了")
        }
    }

    // MARK: state

    private var ringMode: ConnectStatusRing.Mode {
        if app.isWorking { return .working }
        if app.failure != nil { return .failed }
        return .idle
    }

    private static func statusText(for phase: AppModel.Phase) -> String? {
        switch phase {
        case .joiningWiFi: return "加入 Wi-Fi 中"
        case .connecting: return "確認記錄器中"
        default: return nil
        }
    }

    private var failureTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
    }

    // MARK: actions

    private func joinTapped() {
        lastPath = .join
        app.joinAndConnect()
    }

    private func connectTapped() {
        lastPath = .direct
        app.connectDirectly()
    }
}

/// 112pt glass disc with the antenna: idle, working (a turning accent arc around it) or failed.
/// Decorative; the status text says the same.
struct ConnectStatusRing: View {
    enum Mode {
        case idle, working, failed
    }

    let mode: Mode

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(systemName: mode == .failed ? "wifi.exclamationmark" : "antenna.radiowaves.left.and.right")
                .font(.system(size: 42, weight: .regular))
                .foregroundStyle(mode == .failed ? RX.dangerText : RX.accent)
                .frame(width: 112, height: 112)
                .glass(mode == .failed ? .tinted(RX.danger) : .control, in: Circle())
            if mode == .working {
                if reduceMotion {
                    Circle()
                        .stroke(RX.accent.opacity(0.6), lineWidth: 3)
                        .frame(width: 126, height: 126)
                } else {
                    TimelineView(.animation) { context in
                        let period = 1.2
                        let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                        Circle()
                            .trim(from: 0, to: 0.28)
                            .stroke(RX.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .frame(width: 126, height: 126)
                            .rotationEffect(.degrees(turn * 360 - 90))
                    }
                }
            }
        }
        .frame(width: 132, height: 132)
        .accessibilityHidden(true)
    }
}

/// Why connecting failed. Plain guidance text only; no buttons in this card.
struct ConnectFailureCard: View {
    let failure: ConnectFailure

    var body: some View {
        GlassCard(.tinted(RX.danger), cornerRadius: RX.Radius.card) {
            VStack(alignment: .leading, spacing: RX.Space.s8) {
                Label {
                    Text(failure.title)
                        .rxFont(RX.stateTitle)
                        .foregroundStyle(RX.dangerText)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(RX.dangerText)
                }
                Text(failure.message)
                    .rxFont(RX.row)
                    .foregroundStyle(RX.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if failure.suggestsSettings {
                    Label {
                        Text("到 iPhone「設定 > Wi-Fi」確認連著 SNJRX 開頭的網路。第一次使用請到「設定 > 隱私權與安全性 > 區域網路」確認「RX5」已打開。")
                            .rxFont(RX.meta)
                            .foregroundStyle(RX.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "info.circle")
                            .foregroundStyle(RX.textSecondary)
                    }
                    .padding(.top, RX.Space.s4)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The three manual steps (Settings > Wi-Fi), as text.
struct ManualStepsCard: View {
    private let steps = [
        "打開 iPhone「設定 › Wi-Fi」",
        "選 SNJRX 開頭的網路(沒有密碼)",
        "回來按「已經在設定連好了」",
    ]

    @ScaledMetric(relativeTo: .subheadline) private var badgeSize: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(spacing: RX.Space.s12) {
                    Text("\(index + 1)")
                        .rxFont(RXFont(12, .bold, .caption, monoDigits: true))
                        .foregroundStyle(RX.textPrimary)
                        .frame(width: badgeSize, height: badgeSize)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                        .accessibilityLabel("第 \(index + 1) 步")
                    Text(step)
                        .rxFont(RX.step)
                        .foregroundStyle(RX.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, RX.Space.s10)
                .frame(minHeight: 50)
                .overlay(alignment: .bottom) {
                    if index < steps.count - 1 {
                        Rectangle().fill(RX.divider).frame(height: 1)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, RX.Space.s16)
        .padding(.vertical, RX.Space.s6)
        .glass(.card, cornerRadius: RX.Radius.hero)
    }
}

/// The newest thumbnail already cached on the phone (from an earlier session). Disk only, no network.
enum RecentFrame {
    static func newestCachedThumbnail() async -> UIImage? {
        let directory = AppFiles.thumbnailsDirectory
        return await Task.detached(priority: .utility) { loadNewest(in: directory) }.value
    }

    private nonisolated static func loadNewest(in directory: URL) -> UIImage? {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        let newest = urls.filter { $0.pathExtension.lowercased() == "jpg" }.max { modified($0) < modified($1) }
        return newest.flatMap { UIImage(contentsOfFile: $0.path) }
    }
}

#Preview("Connect") {
    let app = AppModel()
    return ConnectView()
        .environmentObject(app)
}

#Preview("Failure card") {
    VStack {
        ConnectFailureCard(failure: ConnectFailure(connectError: CancellationError()))
        ConnectFailureCard(failure: ConnectFailure(title: "記錄器沒有回應", message: "8 秒內沒有收到回應。", suggestsSettings: true))
    }
    .padding(16)
    .glassBackdrop(nil)
}
