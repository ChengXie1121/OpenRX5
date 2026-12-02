import Combine
import SwiftUI
import UIKit

// MARK: - Tabs

enum MainTab: Hashable, CaseIterable, Identifiable {
    case live, library, downloads

    var id: Self { self }

    var title: String {
        switch self {
        case .live: return "即時"
        case .library: return "影片"
        case .downloads: return "已下載"
        }
    }

    var symbol: String {
        switch self {
        case .live: return "dot.radiowaves.left.and.right"
        case .library: return "rectangle.stack"
        case .downloads: return "arrow.down.to.line"
        }
    }
}

/// Hides the floating tab bar while Settings is pushed (Settings has none in the design). Set from the
/// Live navigation path, not from appear/disappear callbacks, so it cannot drift and strand the bar hidden.
final class TabBarChrome: ObservableObject {
    @Published private(set) var isHidden = false

    func setHidden(_ hidden: Bool) {
        guard isHidden != hidden else { return }
        isHidden = hidden
    }
}

/// The floating frosted capsule at the bottom: the active tab is a lighter pill with icon and label,
/// the others are icons only. Content scrolls underneath it.
struct FloatingTabBar: View {
    @Binding var selection: MainTab
    let downloadsBusy: Bool

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 60

    var body: some View {
        HStack(spacing: RX.Space.s4) {
            ForEach(MainTab.allCases) { tab in
                item(tab)
            }
        }
        .padding(6)
        .glass(.chrome, in: Capsule())
        // Like the system tab bar, it stops growing at large sizes; long-press shows the large content viewer.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("分頁")
    }

    private func item(_ tab: MainTab) -> some View {
        let selected = selection == tab
        let badge = tab == .downloads && downloadsBusy
        return Button {
            guard selection != tab else { return }
            withAnimation(RX.Motion.anim(RX.Motion.tabSwitch, reduce: reduceMotion)) { selection = tab }
        } label: {
            HStack(spacing: RX.Space.s8) {
                Image(systemName: tab.symbol)
                    .font(.system(size: selected ? 17 : 19, weight: selected ? .bold : .medium))
                if selected {
                    Text(tab.title)
                        .rxFont(RX.tab)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(selected ? Color.white : RX.textSoft)
            .padding(.horizontal, selected ? RX.Space.s20 : 0)
            .frame(minWidth: 56, minHeight: 48)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.white.opacity(0.20))
                        .overlay {
                            Capsule()
                                .inset(by: 0.5)
                                .strokeBorder(LinearGradient(colors: [.white.opacity(0.30), .clear],
                                                             startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.3)),
                                              lineWidth: 1)
                        }
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .overlay(alignment: .topTrailing) {
                if badge {
                    Circle()
                        .fill(RX.accent)
                        .frame(width: 9, height: 9)
                        .padding(.top, 6)
                        .padding(.trailing, selected ? 8 : 10)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(badge ? "\(tab.title),下載中" : tab.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityShowsLargeContentViewer {
            Label(tab.title, systemImage: tab.symbol)
        }
    }
}

private struct TabBarClearanceKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// Space the floating tab bar takes above the bottom safe area; screens keep their last row above it.
    var tabBarClearance: CGFloat {
        get { self[TabBarClearanceKey.self] }
        set { self[TabBarClearanceKey.self] = newValue }
    }
}

private struct TabBarClearance: ViewModifier {
    @Environment(\.tabBarClearance) private var clearance

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: clearance)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Screen chrome

extension View {
    /// Lets scrolling content end above the floating tab bar.
    func tabBarClearance() -> some View {
        modifier(TabBarClearance())
    }

    /// Every screen draws its own header: no navigation bar, no system tab bar, but swipe-back still works.
    func hidesSystemBars() -> some View {
        toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .background { SwipeBackEnabler().frame(width: 0, height: 0).accessibilityHidden(true) }
    }

    /// Pinned round glass back button at the top left of a pushed screen, optionally with the screen
    /// title beside it (Settings: one row, gap 12).
    func backButtonHeader(_ label: String, title: String? = nil, titleToken: RXFont = RX.settingsTitle) -> some View {
        modifier(BackButtonHeader(label: label, title: title, titleToken: titleToken))
    }
}

private struct BackButtonHeader: ViewModifier {
    let label: String
    let title: String?
    let titleToken: RXFont

    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: RX.Space.s12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(GlassIconButtonStyle())
                .accessibilityLabel(label)
                if let title {
                    // Wraps instead of clipping at large text sizes.
                    ScreenTitle(title, token: titleToken)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, RX.Space.gutter)
            .padding(.top, RX.Space.s4)
            .padding(.bottom, RX.Space.s8)
        }
    }
}

// MARK: - Swipe back without a navigation bar

/// SwiftUI turns off the edge-swipe back gesture when the navigation bar is hidden. This puts it back
/// (only when there is a screen to go back to, so the root never freezes).
private struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = PopGestureDelegate.shared
        }
    }
}

private final class PopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = PopGestureDelegate()

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // The gesture lives on the navigation controller's view, whose next responder is the controller.
        guard let navigation = gestureRecognizer.view?.next as? UINavigationController else { return false }
        return navigation.viewControllers.count > 1
    }
}
