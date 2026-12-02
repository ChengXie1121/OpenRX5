import AVFoundation
import Photos
import UIKit

/// Saves an MP4 from the app's own folder into the photo library (add-only permission).
enum PhotoSaver {
    enum Outcome: Equatable {
        case saved
        /// Permission refused; the player shows the Settings path as guidance text below the message.
        case denied(String)
        case failed(String)
    }

    static func save(videoAt url: URL) async -> Outcome {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        switch status {
        case .authorized, .limited:
            break
        case .denied, .restricted:
            return .denied("RX5 沒有加入「照片」的權限。")
        default:
            return .denied("還沒有取得「照片」的新增權限,請再試一次並在系統詢問時選「允許」。")
        }
        guard UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(url.path) else {
            return .failed("這個影片格式「照片」不接受,沒有存入。")
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
            return .saved
        } catch {
            return .failed("存到照片失敗:\(error.localizedDescription)")
        }
    }
}
