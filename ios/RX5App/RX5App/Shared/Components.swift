import SwiftUI

// MARK: - Buttons

/// Solid accent capsule with dark text. Full width and 56pt by default; `compact` is 44pt and hugs its label.
/// At most one per screen. `showsActive` keeps the accent look while the button is disabled because
/// its own work is running. Disabled otherwise, it turns into quiet glass.
struct PrimaryButtonStyle: ButtonStyle {
    var showsActive = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration, showsActive: showsActive, compact: compact)
    }
}

private struct PrimaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let showsActive: Bool
    let compact: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = isEnabled || showsActive
        configuration.label
            .rxFont(compact ? RX.buttonSmall : RX.button)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(active ? RX.onAccent : RX.textSecondary)
            .padding(.horizontal, compact ? RX.Space.s16 : RX.Space.s20)
            .padding(.vertical, RX.Space.s8)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? RX.minTarget : RX.primaryHeight)
            .background {
                if active {
                    Capsule().fill(RX.accent)
                }
            }
            .modifier(QuietGlass(isOn: !active))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(RX.Motion.anim(.easeOut(duration: RX.Motion.quick), reduce: reduceMotion), value: configuration.isPressed)
    }
}

/// Disabled primary buttons sit on glass instead of the accent fill.
private struct QuietGlass: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.glass(.control, in: Capsule())
        } else {
            content
        }
    }
}

/// Glass capsule (52pt): the secondary action. `destructive` is the red-tinted variant (取消下載, 刪除).
struct GlassButtonStyle: ButtonStyle {
    var destructive = false
    var height: CGFloat = RX.secondaryHeight

    func makeBody(configuration: Configuration) -> some View {
        GlassButtonBody(configuration: configuration, destructive: destructive, height: height)
    }
}

private struct GlassButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let destructive: Bool
    let height: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let foreground = !isEnabled ? RX.textSecondary : (destructive ? RX.dangerText : RX.textPrimary)
        configuration.label
            .rxFont(height >= RX.secondaryHeight ? RX.buttonSecondary : RX.buttonCompact)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .padding(.horizontal, RX.Space.s16)
            .padding(.vertical, RX.Space.s6)
            .frame(maxWidth: .infinity, minHeight: height)
            .glass(destructive && isEnabled ? .tinted(RX.danger) : .control, in: Capsule(), interactive: true)
            // Small variants (36pt) still get a 44pt hit area.
            .frame(minHeight: RX.minTarget)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(RX.Motion.anim(.easeOut(duration: RX.Motion.quick), reduce: reduceMotion), value: configuration.isPressed)
    }
}

/// 44pt round glass button with one symbol. Always give it an accessibility label.
struct GlassIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GlassIconBody(configuration: configuration)
    }
}

private struct GlassIconBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .glassIconLabel()
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(RX.Motion.anim(.easeOut(duration: RX.Motion.quick), reduce: reduceMotion), value: configuration.isPressed)
    }
}

extension View {
    /// The look of `GlassIconButtonStyle`, for labels of `Menu` and `NavigationLink`.
    func glassIconLabel() -> some View {
        font(.system(size: 18, weight: .semibold))
            .foregroundStyle(RX.textPrimary)
            .frame(width: RX.minTarget, height: RX.minTarget)
            .glass(.control, in: Circle(), interactive: true)
            .contentShape(Circle())
    }
}

/// Whole-card taps: no system highlight, the card itself dims and shrinks a little.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardButtonBody(configuration: configuration)
    }
}

private struct CardButtonBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.55)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(RX.Motion.anim(.easeOut(duration: RX.Motion.quick), reduce: reduceMotion), value: configuration.isPressed)
    }
}

// MARK: - StatusPill

struct StatusPill: View {
    enum Tone {
        /// Red fill, white text (REC, 錄影中).
        case recording
        /// Green tint, green text (已下載).
        case ok
        /// Amber tint, amber text (鎖定).
        case warn
        /// Dark shade over media, white text (前鏡頭).
        case media
    }

    let text: String
    var systemImage: String?
    var tone: Tone = .media
    var pulsing = false
    var small = false

    var body: some View {
        HStack(spacing: RX.Space.s6) {
            if pulsing {
                PulsingDot(color: .white, size: small ? 6 : 7)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            Text(text)
        }
        .rxFont(small ? RX.pillSmall : RX.pill)
        .foregroundStyle(foreground)
        .lineLimit(1)
        .padding(.horizontal, small ? RX.Space.s8 : RX.Space.s10)
        .frame(minHeight: small ? 22 : 28)
        .background { background }
        .accessibilityElement(children: .combine)
    }

    private var foreground: Color {
        switch tone {
        case .recording, .media: return .white
        case .ok: return RX.okText
        case .warn: return RX.warnText
        }
    }

    @ViewBuilder
    private var background: some View {
        switch tone {
        case .recording:
            Capsule().fill(RX.recording)
        case .ok:
            Capsule().fill(RX.mediaShade.opacity(0.55))
            Capsule().fill(RX.ok.opacity(0.18))
        case .warn:
            Capsule().fill(RX.mediaShade.opacity(0.55))
            Capsule().fill(RX.warn.opacity(0.18))
        case .media:
            Capsule().fill(.ultraThinMaterial)
            Capsule().fill(RX.mediaShade.opacity(0.55))
        }
    }
}

// MARK: - PulsingDot

/// Dot fading 1 <-> 0.35 every two seconds. Still when Reduce Motion is on.
/// Opacity is computed from the clock, not animated, so the dot never picks up a row's layout animation.
struct PulsingDot: View {
    var color: Color = .white
    var size: CGFloat = 7

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .opacity(reduceMotion ? 1 : Pulse.opacity(at: context.date, period: 2, low: 0.35))
        }
        .accessibilityHidden(true)
    }
}

/// Ease-in-out wave between `low` and 1 with the given period (seconds).
enum Pulse {
    static func opacity(at date: Date, period: Double, low: Double) -> Double {
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let wave = (1 + cos(phase * 2 * .pi)) / 2 // 1 -> 0 -> 1
        return low + (1 - low) * wave
    }
}

// MARK: - Meters

/// 4pt track with a filled segment. Reads as "label, 37%" to VoiceOver.
struct MeterBar: View {
    let fraction: Double
    var tint: Color = RX.accent
    let label: String
    var height: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        Capsule()
            .fill(Color.white.opacity(0.12))
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(tint)
                        .frame(width: proxy.size.width * clamped)
                }
            }
            .clipShape(Capsule())
            .animation(RX.Motion.anim(.easeOut(duration: RX.Motion.quick), reduce: reduceMotion), value: clamped)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(Format.percent(clamped))
    }
}

/// 96pt ring with the percentage in the middle (download, convert, partial).
struct ProgressRing: View {
    let fraction: Double
    var tint: Color = RX.accent

    @ScaledMetric(relativeTo: .title2) private var diameter: CGFloat = 96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        let size = min(diameter, 150)
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.12), lineWidth: 8)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(RX.Motion.anim(.easeOut(duration: RX.Motion.quick), reduce: reduceMotion), value: clamped)
            Text(Format.percent(clamped))
                .rxFont(RX.ringNumeral)
                .foregroundStyle(RX.textPrimary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(RX.Space.s12)
        }
        .padding(4)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Text pieces

/// 30pt heavy screen title (即時, 影片, 已下載).
struct ScreenTitle: View {
    let text: String
    var token: RXFont = RX.screenTitle

    init(_ text: String, token: RXFont = RX.screenTitle) {
        self.text = text
        self.token = token
    }

    var body: some View {
        Text(text)
            .rxFont(token)
            .tracking(-0.02 * token.size)
            .foregroundStyle(RX.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Small bold label above a group of cards (今天, 錄影, 系統).
struct SectionLabel: View {
    let text: String
    var token: RXFont = RX.sectionLabel
    var trailing: String?

    init(_ text: String, token: RXFont = RX.sectionLabel, trailing: String? = nil) {
        self.text = text
        self.token = token
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text)
            Spacer(minLength: RX.Space.s8)
            if let trailing {
                Text(trailing)
                    .monospacedDigit()
                    .foregroundStyle(RX.textSecondary)
            }
        }
        .rxFont(token)
        .foregroundStyle(RX.textSoft)
        .padding(.horizontal, RX.Space.s4)
        .padding(.top, RX.Space.s6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Tinted inline notice (warning, error) with an icon.
struct GlassNotice: View {
    enum Tone {
        case warn, danger
    }

    let text: String
    var title: String?
    var tone: Tone = .warn

    var body: some View {
        HStack(alignment: .top, spacing: RX.Space.s10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 16, weight: .semibold))
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RX.Space.s4) {
                if let title {
                    Text(title)
                        .rxFont(RX.rowStrong)
                }
                Text(text)
                    .rxFont(RX.meta)
                    .foregroundStyle(tone == .warn ? RX.warnBody : RX.textPrimary)
                    .lineSpacing(3)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(tone == .warn ? RX.warnText : RX.dangerText)
        .padding(.horizontal, RX.Space.s14)
        .padding(.vertical, RX.Space.s12)
        .glass(.tinted(tone == .warn ? RX.warn : RX.danger), cornerRadius: RX.Radius.banner)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - StateView

/// Empty / error / waiting state on a frosted card. Inside a List, add `.rxListRow()`.
struct StateView: View {
    enum Icon {
        case symbol(String, tint: Color = RX.textSecondary)
        case progress
    }

    let icon: Icon
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 34

    var body: some View {
        VStack(spacing: RX.Space.s12) {
            switch icon {
            case .symbol(let name, let tint):
                Image(systemName: name)
                    .font(.system(size: min(iconSize, 60), weight: .regular))
                    .foregroundStyle(tint)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .accessibilityHidden(true)
            case .progress:
                ProgressView()
                    .controlSize(.large)
                    .tint(RX.textPrimary)
                    .frame(width: 72, height: 72)
            }
            Text(title)
                .rxFont(RX.stateTitle)
                .foregroundStyle(RX.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .rxFont(RX.meta)
                .foregroundStyle(RX.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 320)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(GlassButtonStyle(height: RX.minTarget))
                    .frame(maxWidth: 240)
                    .padding(.top, RX.Space.s4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, RX.Space.s24)
        .padding(.horizontal, RX.Space.s16)
        .glass(.frost, cornerRadius: RX.Radius.card)
    }
}

// MARK: - Skeleton

/// Pulsing placeholder block for loading lists. Hidden from VoiceOver; the caller adds one element
/// that says the list is loading.
struct SkeletonBlock: View {
    var cornerRadius: CGFloat = RX.Radius.tile
    var aspectRatio: CGFloat = 16.0 / 9.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(RX.placeholder)
                .aspectRatio(aspectRatio, contentMode: .fit)
                .opacity(reduceMotion ? 1 : Pulse.opacity(at: context.date, period: 2.4, low: 0.5))
        }
        .glass(.frost, cornerRadius: cornerRadius)
        .accessibilityHidden(true)
    }
}

// MARK: - List helpers

extension View {
    /// Plain list with no background, so rows can be glass cards while refresh and swipe still work.
    func rxList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.clear)
    }

    /// One transparent, separator-less row with the standard insets.
    func rxListRow(top: CGFloat = 7, leading: CGFloat = RX.Space.gutter, bottom: CGFloat = 7,
                   trailing: CGFloat = RX.Space.gutter) -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing))
    }
}

// MARK: - Previews

#Preview("Components") {
    ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel("按鈕")
            Button {} label: { Label("一鍵連線", systemImage: "wifi") }
                .buttonStyle(PrimaryButtonStyle())
            Button("已經在設定連好了") {}
                .buttonStyle(GlassButtonStyle())
            Button("取消下載") {}
                .buttonStyle(GlassButtonStyle(destructive: true))
            Button {} label: { Image(systemName: "gearshape") }
                .buttonStyle(GlassIconButtonStyle())
                .accessibilityLabel("記錄器設定")
            SectionLabel("Pills")
            HStack {
                StatusPill(text: "REC", tone: .recording, pulsing: true)
                StatusPill(text: "鎖定", systemImage: "lock.fill", tone: .warn)
                StatusPill(text: "已下載", tone: .ok)
                StatusPill(text: "前鏡頭")
            }
            GlassNotice(text: "改設定的功能還在驗證,目前只能查看。")
            GlassCard {
                HStack(spacing: 18) {
                    ProgressRing(fraction: 0.37)
                    MeterBar(fraction: 0.37, label: "下載進度")
                }
            }
            SkeletonBlock()
            StateView(icon: .symbol("film.stack"), title: "記錄器裡還沒有影片", message: "錄一段之後,下拉重新整理。")
        }
        .padding(18)
    }
    .glassBackdrop(nil)
}
