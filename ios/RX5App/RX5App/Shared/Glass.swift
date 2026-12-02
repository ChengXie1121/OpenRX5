import CoreImage
import SwiftUI
import UIKit

// MARK: - Glass surfaces

/// The surfaces of the glass system. On iOS 26+ they are Liquid Glass (`glassEffect`); on older
/// systems `.ultraThinMaterial` with the artboards' fill, white hairline border and top inner highlight.
enum GlassStyle: Equatable {
    /// Dark frosted card (stat cards, tiles, download card): rgba(30,34,42,0.55), border 0.12.
    case frost
    /// Light glass card (steps, downloaded videos, settings groups): white 0.07, border 0.16.
    case card
    /// Round and capsule controls (gear, back, secondary buttons): white 0.08, border 0.20, highlight 0.25.
    case control
    /// The floating tab bar: white 0.07, border 0.20, highlight 0.28, drop shadow.
    case chrome
    /// Tinted notice (banners, warnings, destructive buttons): tint 0.14, border tint 0.35.
    case tinted(Color)

    fileprivate var fill: Color {
        switch self {
        case .frost: return RX.frost.opacity(0.55)
        case .card: return .white.opacity(0.07)
        case .control: return .white.opacity(0.08)
        case .chrome: return .white.opacity(0.07)
        case .tinted(let color): return color.opacity(0.14)
        }
    }

    fileprivate var border: Color {
        switch self {
        case .frost: return .white.opacity(0.12)
        case .card: return .white.opacity(0.16)
        case .control, .chrome: return .white.opacity(0.20)
        case .tinted(let color): return color.opacity(0.35)
        }
    }

    fileprivate var highlight: Color? {
        switch self {
        case .control: return .white.opacity(0.25)
        case .chrome: return .white.opacity(0.28)
        default: return nil
        }
    }

    /// Liquid Glass is for the navigation and control layer only (tab bar, round buttons, banners and
    /// buttons). Content cards stay frosted material on every OS: glass cannot sample other glass, so the
    /// floating bar would render inconsistently over glass cards, and each glass view is its own sampling layer.
    fileprivate var usesLiquidGlass: Bool {
        switch self {
        case .control, .chrome, .tinted: return true
        case .frost, .card: return false
        }
    }

    @available(iOS 26.0, *)
    fileprivate func glass(interactive: Bool) -> Glass {
        let base: Glass
        switch self {
        case .frost: base = .regular.tint(RX.frost.opacity(0.5))
        case .card, .control, .chrome: base = .regular
        case .tinted(let color): base = .regular.tint(color.opacity(0.28))
        }
        return base.interactive(interactive)
    }
}

private struct GlassSurface<S: InsettableShape>: ViewModifier {
    let style: GlassStyle
    let shape: S
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), style.usesLiquidGlass {
            content.glassEffect(style.glass(interactive: interactive), in: shape)
        } else {
            content
                .background {
                    ZStack {
                        if style == .chrome {
                            // Drop shadow (0 12px 32px rgba(0,0,0,0.35)) painted only outside the shape, like
                            // CSS box-shadow: the see-through fill must show the content, not a dark blob.
                            shape.fill(Color.black.opacity(0.35))
                                .blur(radius: 16)
                                .offset(y: 12)
                                .mask {
                                    ZStack {
                                        Rectangle().padding(-64)
                                        shape.fill(Color.black).blendMode(.destinationOut)
                                    }
                                    .compositingGroup()
                                }
                        }
                        shape.fill(.ultraThinMaterial)
                        shape.fill(style.fill)
                    }
                }
                .overlay {
                    shape.strokeBorder(style.border, lineWidth: 1)
                    if let highlight = style.highlight {
                        // `inset 0 1px 0 rgba(255,255,255,x)`: a brighter line along the top inner edge.
                        shape.inset(by: 1)
                            .strokeBorder(LinearGradient(colors: [highlight, .clear],
                                                         startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.3)),
                                          lineWidth: 1)
                    }
                }
        }
    }
}

extension View {
    /// Puts the view on a glass surface of the given shape.
    func glass<S: InsettableShape>(_ style: GlassStyle, in shape: S, interactive: Bool = false) -> some View {
        modifier(GlassSurface(style: style, shape: shape, interactive: interactive))
    }

    /// Glass on a continuous rounded rectangle.
    func glass(_ style: GlassStyle, cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        glass(style, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), interactive: interactive)
    }
}

private struct GlassContainer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer { content }
        } else {
            content
        }
    }
}

extension View {
    /// Groups neighbouring glass controls (e.g. the header chip and gear) so Liquid Glass samples them together.
    func glassControlGroup() -> some View {
        modifier(GlassContainer())
    }
}

/// A full-width card on a glass surface.
struct GlassCard<Content: View>: View {
    var style: GlassStyle
    var cornerRadius: CGFloat
    var padding: EdgeInsets
    private let content: Content

    init(_ style: GlassStyle = .frost, cornerRadius: CGFloat = RX.Radius.card, padding: CGFloat = RX.Space.s16,
         @ViewBuilder content: () -> Content) {
        self.init(style, cornerRadius: cornerRadius,
                  padding: EdgeInsets(top: padding, leading: padding, bottom: padding, trailing: padding),
                  content: content)
    }

    init(_ style: GlassStyle = .frost, cornerRadius: CGFloat = RX.Radius.card, padding: EdgeInsets,
         @ViewBuilder content: () -> Content) {
        self.style = style
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .glass(style, cornerRadius: cornerRadius)
    }
}

// MARK: - Backdrop

/// The page background: the latest recorder image, heavily blurred, under a dark scrim. Without an
/// image (or with Reduce Transparency on) it is the solid ground color. Decorative and never hit-tested.
struct GlassBackdrop: View, Equatable {
    let image: UIImage?
    /// True when `image` is already small, blurred and saturated (`BackdropBlur`), so no live filter runs.
    var isPreblurred = false

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    nonisolated static func == (lhs: GlassBackdrop, rhs: GlassBackdrop) -> Bool {
        lhs.image === rhs.image && lhs.isPreblurred == rhs.isPreblurred
    }

    var body: some View {
        ZStack {
            RX.bg
            if let image, !reduceTransparency {
                GeometryReader { proxy in
                    // CSS: inset -40px, blur(40–48px) saturate(1.3), opacity 0.5–0.6. Oversized so the
                    // blur never pulls the dark ground in at the edges.
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width + 80, height: proxy.size.height + 80)
                        .blur(radius: isPreblurred ? 0 : 42)
                        .saturation(isPreblurred ? 1 : 1.3)
                        .opacity(0.55)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
                // Slightly darker than the lightest artboard scrim so secondary text (RX.textSecondary)
                // keeps 4.5:1 even straight on the backdrop over a bright, overexposed frame (about 5.1:1).
                // RX.textQuiet does not (about 3.5:1): never put text in it directly on the backdrop.
                RX.scrim.opacity(0.6)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Sets the screen background to the blurred recorder image (or the solid ground).
    func glassBackdrop(_ image: UIImage?) -> some View {
        background { GlassBackdrop(image: image).equatable() }
    }
}

// MARK: - Pre-blurred live backdrop

/// Shrinks a recorder frame and blurs it once, off the main thread, so the live backdrop is a tiny
/// still image instead of a full-resolution frame under a screen-sized live Gaussian filter.
enum BackdropBlur {
    /// About the width of the oversized backdrop (screen + 80pt) divided by ~3.7: blur radius 42pt
    /// on screen is about 11px here.
    private nonisolated static let width: CGFloat = 128
    private nonisolated static let sigma: Double = 11
    /// CIContext is thread-safe; one shared context avoids rebuilding it every second.
    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])

    nonisolated static func prepare(_ frame: UIImage) -> UIImage? {
        let size = frame.size
        guard size.width > 0, size.height > 0 else { return nil }
        let target = CGSize(width: width, height: max(1, (width * size.height / size.width).rounded()))
        let small = frame.preparingThumbnail(of: target) ?? redraw(frame, to: target)
        guard let cgImage = small.cgImage else { return nil }
        let input = CIImage(cgImage: cgImage)
        let output = input
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.3])
            .cropped(to: input.extent)
        guard let result = context.createCGImage(output, from: input.extent) else { return nil }
        return UIImage(cgImage: result)
    }

    private nonisolated static func redraw(_ frame: UIImage, to size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            frame.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
