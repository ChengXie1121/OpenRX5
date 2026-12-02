import SwiftUI

@main
struct RX5AppApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(app)
                .environmentObject(app.library)
                .environmentObject(app.downloads)
                .environmentObject(app.thumbnails)
                .environmentObject(app.localVideos)
                .tint(RX.accent)
        }
    }
}
