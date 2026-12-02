import SwiftUI

/// Connect screen until the handshake succeeded, then the three tabs.
struct ContentView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            RX.bg.ignoresSafeArea()
            if app.phase == .connected {
                MainTabView()
                    .transition(.opacity)
            } else {
                ConnectView()
                    .transition(.opacity)
            }
        }
        .animation(RX.Motion.anim(.easeInOut(duration: RX.Motion.fast), reduce: reduceMotion), value: app.phase == .connected)
        .onChange(of: app.phase) { phase in
            if phase == .connected { Haptics.success() }
        }
    }
}

/// The system `TabView` keeps each tab's navigation and appear/disappear behavior (the live stream and
/// thumbnail requests depend on it); its bar is hidden and the floating glass capsule drawn on top.
struct MainTabView: View {
    @EnvironmentObject private var downloads: DownloadCenter
    @StateObject private var recorder = RecorderStatus()
    @StateObject private var chrome = TabBarChrome()
    @State private var selection = MainTab.live
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let safeBottom = proxy.safeAreaInsets.bottom
            // Artboard: the capsule sits 28pt above the screen edge, slightly into the home-indicator area.
            let barBottom = safeBottom > 0 ? max(safeBottom - 6, 12) : 12
            let clearance = FloatingTabBar.height + barBottom - safeBottom + RX.Space.s14
            TabView(selection: $selection) {
                LiveView(isTabSelected: selection == .live)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(MainTab.live)
                LibraryView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(MainTab.library)
                DownloadsView(selection: $selection)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(MainTab.downloads)
            }
            .environment(\.tabBarClearance, clearance)
            .overlay(alignment: .bottom) {
                if !chrome.isHidden {
                    FloatingTabBar(selection: $selection, downloadsBusy: downloads.isBusy)
                        .offset(y: safeBottom - barBottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(RX.Motion.anim(RX.Motion.smoothOut(RX.Motion.fast), reduce: reduceMotion), value: chrome.isHidden)
        }
        .environmentObject(recorder)
        .environmentObject(chrome)
        // A change cut short earlier (app killed mid-flow) is noticed here, on connecting and after every reconnect.
        .task {
            await recorder.attach(client: app.client)
            await recorder.checkInterruptedWrite(client: app.client)
        }
        .onChange(of: app.isReconnecting) { reconnecting in
            if !reconnecting { Task { await recorder.checkInterruptedWrite(client: app.client) } }
        }
    }
}

#Preview("Connect") {
    let app = AppModel()
    return ContentView()
        .environmentObject(app)
        .environmentObject(app.library)
        .environmentObject(app.downloads)
        .environmentObject(app.thumbnails)
        .environmentObject(app.localVideos)
}
