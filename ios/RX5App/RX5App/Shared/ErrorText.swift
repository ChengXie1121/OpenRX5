import Foundation
import RX5Kit

/// Turns RX5Kit errors into messages that say what happened and what to do next.
nonisolated enum ErrorText {
    static func describe(_ error: Error) -> String {
        switch error {
        case let e as RX5Error: return describe(e)
        case let e as TransferError: return describe(e)
        case let e as FilePathError: return "檔案路徑不合法,已拒絕(\(e))。"
        case let e as TSDemuxError: return "影片格式無法處理,沒有產生 MP4(\(e))。"
        case let e as MediaError: return describe(e)
        case let e as MJPEGError: return "即時畫面格式不符(\(e))。"
        case let e as LayoutSwitchError: return describe(e)
        case let e as SettingChangeError: return describe(e)
        case is CancellationError: return "已取消。"
        default: return error.localizedDescription
        }
    }

    static func describe(_ error: RX5Error) -> String {
        switch error {
        case .timeout:
            return "記錄器 8 秒內沒有回應。確認 iPhone 連著記錄器的 Wi-Fi,再試一次。"
        case .transport(let code):
            if code == .notConnectedToInternet {
                return "連不到記錄器。若第一次使用,請到「設定 > 隱私權與安全性 > 區域網路」允許 RX5,並確認已連上記錄器 Wi-Fi。"
            }
            return "連不到記錄器(網路錯誤 \(code.rawValue))。確認 iPhone 連著記錄器的 Wi-Fi。"
        case .notRX5:
            return "這個裝置不是 RX5 記錄器(識別碼不符),已停止,沒有送出其他指令。"
        case .http(let status):
            return "記錄器回應 HTTP \(status),不是預期的結果。"
        case .parse(let reason):
            return "記錄器的回應無法解讀:\(reason)"
        case .commandFailed(let command, let status):
            return "記錄器拒絕了指令 \(command)(狀態 \(status))。"
        }
    }

    static func describe(_ error: LayoutSwitchError) -> String {
        switch error {
        case .notInRecordingMode:
            return "記錄器不在錄影模式,沒有送出切換。"
        case .notApplied(_, let reported):
            return "記錄器回應成功,但 3 秒內讀回的配置還是 \(reported ?? "讀不到")。再試一次。"
        }
    }

    static func describe(_ error: SettingChangeError) -> String {
        switch error {
        case .busy:
            return "另一個寫入還在進行,等它結束再試。"
        case .notRecording:
            return "記錄器目前不在錄影,沒有改設定。讓它錄影之後再改。"
        case .invalidValue:
            return "這個值不允許,沒有送出。"
        case .stopNotConfirmed:
            return "記錄器沒有確認停錄,所以沒有改設定。錄影已確認還在進行。"
        case .notApplied(_, let reported):
            return "記錄器回應成功,但 5 秒內讀回的值還是 \(reported ?? "讀不到")。錄影已恢復,再試一次。"
        case .resumeFailed:
            return "記錄器沒有恢復錄影。按「再試恢復錄影」,或直接在記錄器上開始錄影。"
        }
    }

    static func describe(_ error: TransferError) -> String {
        switch error {
        case .notFound:
            return "記錄器上找不到這個檔案(404)。它可能已被循環錄影覆蓋,請重新整理清單。"
        case .badStatus(let status):
            return "記錄器回應 HTTP \(status),下載中止。"
        case .contentLengthMismatch(let expected, let actual):
            return "檔案大小不符(清單 \(Format.bytes(expected)),伺服器 \(Format.bytes(actual)))。沒有產生影片,請重新整理後再試。"
        case .rangeMismatch(let reason):
            return "續傳時檔案長度不一致(\(reason)),已丟棄暫存。請重新下載。"
        case .shortBody(let expected, let received):
            return "只收到 \(Format.bytes(received)) / \(Format.bytes(expected)),檔案不完整,沒有產生影片。"
        case .moreThanExpected(let expected):
            return "收到的資料超過預期的 \(Format.bytes(expected)),下載中止。"
        }
    }

    static func describe(_ error: MediaError) -> String {
        switch error {
        case .outputExists: return "本機已經有同名的 MP4。"
        case .noAudio, .missingParameterSets, .streamDoesNotStartWithKeyframe, .parameterSetsChanged:
            return "這段影片的編碼和預期不同,無法轉成 MP4(\(error))。"
        default: return "轉成 MP4 失敗(\(error))。"
        }
    }
}
