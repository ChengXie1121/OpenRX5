import Foundation
import NetworkExtension
import RX5Kit

/// What the connect screen shows when joining the WiFi or the first handshake fails.
struct ConnectFailure: Equatable {
    var title: String
    var message: String
    /// Show the guidance text with the system Settings paths (WiFi or local network permission could be the cause).
    var suggestsSettings: Bool

    init(title: String, message: String, suggestsSettings: Bool = false) {
        self.title = title
        self.message = message
        self.suggestsSettings = suggestsSettings
    }

    init(connectError error: Error) {
        switch error {
        case RX5Error.timeout:
            self.init(title: "記錄器沒有回應",
                      message: "8 秒內沒有收到記錄器的回應。",
                      suggestsSettings: true)
        case RX5Error.transport(let code) where code == .notConnectedToInternet:
            self.init(title: "可能沒有允許「區域網路」",
                      message: "系統擋下了區域網路連線。",
                      suggestsSettings: true)
        case RX5Error.transport(let code):
            self.init(title: "連不到記錄器",
                      message: "網路錯誤 \(code.rawValue)。確認 iPhone 已連上記錄器的 Wi-Fi(名稱通常以 SNJRX 開頭)。",
                      suggestsSettings: true)
        case RX5Error.notRX5:
            self.init(title: "這不是 RX5 記錄器",
                      message: "對方回應了,但識別碼和 RX5 不符。為了安全,已停止,沒有再送出任何指令。確認你連的是記錄器的 Wi-Fi。")
        case RX5Error.http(let status):
            self.init(title: "記錄器回應異常",
                      message: "HTTP \(status),不是預期的結果。稍後再試;若持續發生,請重新啟動記錄器。")
        case RX5Error.parse(let reason):
            self.init(title: "記錄器回應無法解讀", message: reason)
        case RX5Error.commandFailed(let command, let status):
            self.init(title: "記錄器拒絕連線指令", message: "指令 \(command) 回報狀態 \(status)。")
        default:
            self.init(title: "連線失敗", message: error.localizedDescription)
        }
    }

    /// The `NEHotspotConfigurationError` behind `error`, if it is one (it is an NSError code, not a Swift error type).
    static func hotspotCode(of error: Error) -> NEHotspotConfigurationError? {
        let nsError = error as NSError
        guard nsError.domain == NEHotspotConfigurationErrorDomain else { return nil }
        return NEHotspotConfigurationError(rawValue: nsError.code)
    }

    init(hotspotError error: Error) {
        if let code = Self.hotspotCode(of: error) {
            switch code {
            case .invalidSSID:
                self.init(title: "找不到記錄器的 Wi-Fi",
                          message: "找不到 SNJRX 開頭的 Wi-Fi。確認記錄器已開機、在旁邊,再按一次一鍵連線。")
            case .invalidWPAPassphrase:
                self.init(title: "無法加入 Wi-Fi",
                          message: "系統回報:\(error.localizedDescription)。可以照下方步驟到「設定」手動連線,再按「已經在設定連好了」。",
                          suggestsSettings: true)
            case .userDenied:
                self.init(title: "你取消了加入網路", message: "要使用一鍵連線,請在系統詢問時選「加入」。也可以改用「已經在設定連好了」。")
            case .applicationIsNotInForeground:
                self.init(title: "App 不在前景", message: "請保持 RX5 開著,再按一次一鍵連線。")
            case .pending:
                self.init(title: "已有一個加入網路的要求在處理中", message: "請稍等幾秒再試。")
            default:
                self.init(title: "無法加入 Wi-Fi",
                          message: "系統回報:\(error.localizedDescription)。可以照下方步驟到「設定」手動連線,再按「已經在設定連好了」。",
                          suggestsSettings: true)
            }
        } else {
            self.init(title: "無法加入 Wi-Fi", message: error.localizedDescription, suggestsSettings: true)
        }
    }
}
