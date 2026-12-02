import Combine
import SwiftUI

/// One "存到照片" action and its result, shared by the player and the downloaded list's top card.
final class PhotoSaveTask: ObservableObject {
    enum Result: Equatable {
        case saved
        /// `offersSettings`: show the Settings path for the Photos permission as guidance text.
        case failed(String, offersSettings: Bool)
    }

    @Published private(set) var isSaving = false
    @Published private(set) var result: Result?

    func save(_ video: LocalVideo) {
        guard !isSaving else { return }
        isSaving = true
        result = nil
        Task {
            let outcome = await PhotoSaver.save(videoAt: video.url)
            isSaving = false
            switch outcome {
            case .saved:
                SavedToPhotos.shared.mark(video)
                result = .saved
            case .denied(let text): result = .failed(text, offersSettings: true)
            case .failed(let text): result = .failed(text, offersSettings: false)
            }
        }
    }

    func reset() {
        result = nil
    }
}

/// Which downloaded videos were saved to Photos from this app (UI state on the phone only: a small
/// UserDefaults list of local video ids; it never talks to the recorder or the network).
final class SavedToPhotos: ObservableObject {
    static let shared = SavedToPhotos()

    private static let defaultsKey = "savedToPhotosVideoIDs"
    @Published private(set) var ids: Set<String>

    private init() {
        ids = Set(UserDefaults.standard.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    func contains(_ video: LocalVideo) -> Bool {
        ids.contains(video.id)
    }

    func mark(_ video: LocalVideo) {
        guard !ids.contains(video.id) else { return }
        ids.insert(video.id)
        UserDefaults.standard.set(Array(ids).sorted(), forKey: Self.defaultsKey)
    }
}

/// Button label: spinner while saving.
struct SaveToPhotosLabel: View {
    let isSaving: Bool

    var body: some View {
        if isSaving {
            HStack(spacing: RX.Space.s8) {
                ProgressView().tint(RX.onAccent)
                Text("存檔中…")
            }
        } else {
            Text("存到照片")
        }
    }
}

/// The saved / failed line under a save button.
struct PhotoSaveResultView: View {
    let result: PhotoSaveTask.Result

    var body: some View {
        switch result {
        case .saved:
            Label("已存到照片", systemImage: "checkmark.circle.fill")
                .rxFont(RX.meta)
                .foregroundStyle(RX.okText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
        case .failed(let text, let offersSettings):
            VStack(alignment: .leading, spacing: RX.Space.s8) {
                GlassNotice(text: text, tone: .danger)
                if offersSettings {
                    Text("到 iPhone「設定 > 隱私權與安全性 > 照片 > RX5」,選「僅限加入照片」後再按一次「存到照片」。")
                        .rxFont(RX.meta)
                        .foregroundStyle(RX.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .transition(.opacity)
        }
    }
}

extension View {
    /// Haptic and VoiceOver announcement when a save finishes.
    func announcesPhotoSave(_ result: PhotoSaveTask.Result?) -> some View {
        onChange(of: result) { result in
            switch result {
            case .saved:
                Haptics.success()
                Announce.say("已存到照片")
            case .failed(let text, _):
                Announce.say(text)
            case nil:
                break
            }
        }
    }
}
