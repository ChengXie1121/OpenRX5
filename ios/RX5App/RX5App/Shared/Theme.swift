import SwiftUI
import UIKit

/// Design tokens for the "B 霧面" (glass) design: color, type, spacing, radii and motion.
/// Values come from the original design artboards (not in this repo). The app is locked to dark mode
/// (UIUserInterfaceStyle = Dark), so every color is a fixed value. Components refer to these names only.
/// (All copy in the app is pending PM confirmation.)
nonisolated enum RX {
    // MARK: color

    /// Page ground behind the blurred recorder image, and the fallback when there is no image.
    static let bg = Color(hex: 0x0A0D12)
    /// Dark layer over the blurred recorder image (8,10,14).
    static let scrim = Color(hex: 0x080A0E)
    static let textPrimary = Color(hex: 0xF3F6FA)
    /// Values, meta lines.
    static let textSecondary = Color(hex: 0xAEB6C2)
    /// Section labels, subtitles, inactive tab icons.
    static let textSoft = Color(hex: 0xC9D1DC)
    /// Footnotes (6:1 on the ground).
    static let textQuiet = Color(hex: 0x8C95A3)
    /// Bright blue: tappable, main progress.
    static let accent = Color(hex: 0x7CC0FF)
    /// Text on solid accent buttons.
    static let onAccent = Color(hex: 0x06121E)
    /// Connected dot.
    static let ok = Color(hex: 0x4ADE80)
    /// Downloaded / saved text.
    static let okText = Color(hex: 0x6EE7A0)
    /// REC and 錄影中 pills (white text on it).
    static let recording = Color(red: 220 / 255, green: 38 / 255, blue: 38 / 255).opacity(0.9)
    /// Destructive tint (cancel download, delete, errors).
    static let danger = Color(hex: 0xF87171)
    static let dangerText = Color(hex: 0xFCA5A5)
    /// Warning tint (reconnecting, playback mode, read-only notice).
    static let warn = Color(hex: 0xFFB340)
    static let warnText = Color(hex: 0xFFD9A0)
    static let warnBody = Color(hex: 0xFFE4BC)
    /// iOS switch green.
    static let switchOn = Color(hex: 0x34C759)
    /// Dark glass "frost" card tint (30,34,42).
    static let frost = Color(hex: 0x1E222A)
    /// Strip over media (10,12,16).
    static let mediaShade = Color(hex: 0x0A0C10)
    /// Hairline between rows inside a card.
    static let divider = Color.white.opacity(0.08)
    /// Placeholder fill for thumbnails and skeletons.
    static let placeholder = Color.white.opacity(0.06)
    static let videoBlack = Color.black

    // MARK: type (every token scales with Dynamic Type through `rxFont`)

    static let brand = RXFont(40, .heavy, .largeTitle)
    /// 即時 / 影片 / 已下載
    static let screenTitle = RXFont(30, .heavy, .largeTitle)
    /// Big start time on the detail and player screens.
    static let detailTitle = RXFont(32, .heavy, .largeTitle, monoDigits: true)
    static let settingsTitle = RXFont(28, .heavy, .title)
    static let statNumeral = RXFont(30, .bold, .title, monoDigits: true)
    static let statUnit = RXFont(15, .regular, .subheadline)
    static let ringNumeral = RXFont(24, .heavy, .title2, monoDigits: true)
    static let heroNumeral = RXFont(22, .bold, .title2, monoDigits: true)
    static let cardTitle = RXFont(20, .bold, .title3, monoDigits: true)
    static let tileTitle = RXFont(17, .bold, .headline, monoDigits: true)
    static let stateTitle = RXFont(17, .bold, .headline)
    static let button = RXFont(17, .heavy, .headline)
    static let buttonSecondary = RXFont(16, .bold, .callout)
    static let buttonCompact = RXFont(15, .bold, .subheadline)
    static let buttonSmall = RXFont(14, .heavy, .subheadline)
    static let row = RXFont(15, .regular, .subheadline)
    static let rowStrong = RXFont(15, .semibold, .subheadline)
    static let rowValue = RXFont(15, .regular, .subheadline, monoDigits: true)
    static let step = RXFont(14, .regular, .subheadline)
    static let tab = RXFont(14, .bold, .subheadline)
    static let groupLabel = RXFont(14, .bold, .subheadline)
    static let sectionLabel = RXFont(13, .bold, .footnote)
    static let meta = RXFont(13, .regular, .footnote, monoDigits: true)
    static let chip = RXFont(13, .semibold, .footnote)
    static let caption = RXFont(12, .regular, .caption, monoDigits: true)
    static let pill = RXFont(12, .bold, .caption)
    static let pillSmall = RXFont(11, .bold, .caption2)

    // MARK: spacing, radii, targets

    enum Space {
        static let s2: CGFloat = 2
        static let s4: CGFloat = 4
        static let s6: CGFloat = 6
        static let s8: CGFloat = 8
        static let s10: CGFloat = 10
        static let s12: CGFloat = 12
        static let s14: CGFloat = 14
        static let s16: CGFloat = 16
        static let s20: CGFloat = 20
        static let s24: CGFloat = 24
        /// Side margin of every screen.
        static let gutter: CGFloat = 18
    }

    enum Radius {
        /// Video, hero and large cards.
        static let hero: CGFloat = 24
        static let card: CGFloat = 22
        static let tile: CGFloat = 20
        static let banner: CGFloat = 18
        static let option: CGFloat = 14
        static let thumbnail: CGFloat = 12
    }

    static let minTarget: CGFloat = 44
    static let primaryHeight: CGFloat = 56
    static let secondaryHeight: CGFloat = 52

    // MARK: motion

    enum Motion {
        static let quick = 0.15
        static let fast = 0.25
        static let slow = 0.4

        static func smoothOut(_ duration: Double) -> Animation {
            .timingCurve(0.22, 1, 0.36, 1, duration: duration)
        }

        static let iconSwap = Animation.spring(response: 0.3, dampingFraction: 1)
        static let tabSwitch = Animation.spring(response: 0.35, dampingFraction: 0.85)

        static func bounce(_ duration: Double) -> Animation {
            .timingCurve(0.34, 1.36, 0.64, 1, duration: duration)
        }

        /// nil when Reduce Motion is on, so the change happens without animating.
        static func anim(_ animation: Animation, reduce: Bool) -> Animation? {
            reduce ? nil : animation
        }
    }
}

/// A type size from the artboards, tied to the text style it scales with.
nonisolated struct RXFont: Sendable {
    let size: CGFloat
    let weight: Font.Weight
    let style: Font.TextStyle
    let monoDigits: Bool

    init(_ size: CGFloat, _ weight: Font.Weight, _ style: Font.TextStyle, monoDigits: Bool = false) {
        self.size = size
        self.weight = weight
        self.style = style
        self.monoDigits = monoDigits
    }
}

extension RXFont {
    /// The artboard size scaled like `style` at the given Dynamic Type size.
    func font(at dynamicTypeSize: DynamicTypeSize) -> Font {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let scaled = UIFontMetrics(forTextStyle: Self.uiTextStyle(style)).scaledValue(for: size, compatibleWith: traits)
        let font = Font.system(size: scaled, weight: weight)
        return monoDigits ? font.monospacedDigit() : font
    }

    private static func uiTextStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: return .largeTitle
        case .title: return .title1
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .callout: return .callout
        case .footnote: return .footnote
        case .caption: return .caption1
        case .caption2: return .caption2
        default: return .body
        }
    }
}

private struct ScaledFontModifier: ViewModifier {
    let token: RXFont

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.font(token.font(at: dynamicTypeSize))
    }
}

extension View {
    /// Applies an artboard type size that follows Dynamic Type.
    func rxFont(_ token: RXFont) -> some View {
        modifier(ScaledFontModifier(token: token))
    }
}

extension Color {
    /// `0xRRGGBB`
    nonisolated init(hex: UInt32, opacity: Double = 1) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Success / error taps. Only fired from `.onChange`, never on first render.
enum Haptics {
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func error() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}

/// VoiceOver announcements for results that arrive later (saved, download finished, connect failed).
enum Announce {
    static func say(_ text: String) {
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}
