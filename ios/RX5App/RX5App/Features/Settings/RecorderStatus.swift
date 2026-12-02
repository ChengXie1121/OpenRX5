import Combine
import Foundation
import RX5Kit
import UIKit

/// Recorder readouts for the live screen and the settings screen (3014, 3017, 2016, 2009, 3012), plus the
/// approved writes: the live layout (3028) through `selectViewMode`, and the seven recording settings
/// through `changeSetting` (stop, write, resume). Both go through one gate in RX5Kit, one at a time.
final class RecorderStatus: ObservableObject {
    /// 3014: every setting's current value, keyed by command number.
    @Published private(set) var settings: [String: String]?
    @Published private(set) var settingsError: String?
    @Published private(set) var isLoadingSettings = false
    /// 3017: free bytes on the card.
    @Published private(set) var freeBytes: Int64?
    /// 2016: seconds recorded in the current segment (inferred), and when it was read.
    @Published private(set) var segment: (seconds: Int, readAt: Date)?
    /// 2009: remaining recordable seconds (inferred).
    @Published private(set) var remainingSeconds: Int?
    /// 3012 `<String>`, e.g. `DVR52AFHW3_YL_V3.19_TS`.
    @Published private(set) var firmwareString: String?
    /// The last live-screen read that failed (shown under the cards, not swallowed).
    @Published private(set) var liveNote: String?

    /// A layout switch is in flight; both entry points are disabled meanwhile.
    @Published private(set) var isSwitchingLayout = false
    /// Why the last switch was refused or failed (shown under the mode bar and the settings card).
    @Published private(set) var layoutError: String?
    /// RX5Kit's write gate is held (setting change, layout switch or resume), mirrored by a callback.
    @Published private(set) var gateBusy = false
    /// This object started a write that has not reached the gate yet (blocks a double tap).
    @Published private var startingWrite = false
    /// Which step of a setting change or resume is running (nil when none).
    @Published private(set) var writeStage: SettingChangeStep?
    /// Why the last setting change was refused or failed (shown on the settings page).
    @Published private(set) var settingError: String?
    /// The recorder is not confirmed recording after a change (resume failed, or an earlier change was
    /// interrupted): red warning on the live and settings screens, with a button to try again.
    @Published private(set) var recordingNotResumed = false
    /// The user's choice of the app-drawn stacked view (needs the recorder on front-large).
    @Published private(set) var prefersStacked = UserDefaults.standard.bool(forKey: RecorderStatus.stackedKey)

    static let livePollInterval: Duration = .seconds(20)
    private static let stackedKey = "rx5.live.prefersStacked"

    /// Any write flow is running; every write control is disabled meanwhile.
    var isWriting: Bool { gateBusy || startingWrite || isSwitchingLayout }

    var viewMode: LiveViewMode? {
        LiveViewMode.resolve(prefersStacked: prefersStacked, device: readout.screenLayout?.liveLayout)
    }

    var readout: RecorderSettingsReadout { RecorderSettingsReadout(values: settings ?? [:]) }

    /// True when 3014 says recording (2016 = 1); otherwise falls back to the segment counter.
    var isRecording: Bool? {
        if let flag = settings?["2016"] { return flag == "1" }
        return segment.map { $0.seconds > 0 }
    }

    // MARK: live screen

    /// Runs while the live stream runs; cancelling the task stops it.
    func pollLive(client: RX5Client) async {
        while !Task.isCancelled {
            await refreshLive(client: client)
            try? await Task.sleep(for: Self.livePollInterval)
        }
    }

    private func refreshLive(client: RX5Client) async {
        var failures: [String] = []
        do {
            let response = try await client.function(.recordedSeconds)
            segment = response.intValue.map { (Int($0), Date()) }
        } catch is CancellationError {
            return
        } catch {
            failures.append(ErrorText.describe(error))
        }
        do {
            let response = try await client.function(.remainingRecordSeconds)
            remainingSeconds = response.intValue.map { Int($0) }
        } catch is CancellationError {
            return
        } catch {
            failures.append(ErrorText.describe(error))
        }
        if await readFreeSpace(client: client, failures: &failures) == false { return }
        if await readSettings(client: client, failures: &failures) == false { return }
        liveNote = failures.first.map { "有些記錄器狀態讀不到:\($0)" }
    }

    // MARK: writes

    /// Mirrors the Kit's write gate into `gateBusy`. Call once when the screens appear.
    func attach(client: RX5Client) async {
        let me = WeakStatus(self)
        await client.observeWriteActivity { busy in
            Task { @MainActor in
                guard let status = me.value else { return }
                let wasBusy = status.gateBusy
                status.gateBusy = busy
                // A flow started from a screen that is gone ends here: look at the marker again, so a
                // recovery that failed is reported on the screen that is showing now.
                if wasBusy, !busy { await status.checkInterruptedWrite(client: client) }
            }
        }
    }

    /// After (re)connecting: a change that was cut short (app killed, backgrounded too long) leaves a
    /// marker; when the recorder is not recording, show the warning and the resume button.
    func checkInterruptedWrite(client: RX5Client) async {
        if await client.interruptedWriteNeedsResume() { recordingNotResumed = true }
    }

    /// Switches the live layout (3028). `blockedReason` comes from `AppModel.writeBlockReason`; when set,
    /// nothing is sent. RX5Client also refuses outside recording mode (3037 != 1), while another write
    /// runs, and skips the write when 3014 already has the layout. The open stream is not restarted:
    /// W7 showed the same connection switches picture in place (3014 follows within 0.3 s).
    func selectViewMode(_ mode: LiveViewMode, client: RX5Client, blockedReason: String?) async {
        guard !isWriting else { return }
        if let blockedReason {
            layoutError = blockedReason
            return
        }
        isSwitchingLayout = true
        layoutError = nil
        defer { isSwitchingLayout = false }
        do {
            _ = try await client.switchLiveLayout(to: mode.requiredLayout)
            setPrefersStacked(mode == .stacked)
            var failures: [String] = []
            _ = await readSettings(client: client, failures: &failures)
        } catch is CancellationError {
            return
        } catch {
            layoutError = "畫面配置沒有切換:\(ErrorText.describe(error))"
            var failures: [String] = []
            _ = await readSettings(client: client, failures: &failures) // show what the recorder really has
        }
    }

    /// Changes one recording setting: stop, write, read back, resume (RX5Client.changeSetting). Takes
    /// about 20 seconds without recording. A background task keeps the recovery running if the app is
    /// sent to the background; if iOS ends it early, the marker in RX5Kit makes the next connection warn.
    func changeSetting(_ setting: RecorderSetting, to value: Int, client: RX5Client, blockedReason: String?) async {
        guard !isWriting else { return }
        if let blockedReason {
            settingError = blockedReason
            return
        }
        startingWrite = true
        settingError = nil
        let background = BackgroundWork(name: "rx5.settingChange")
        defer {
            background.end()
            writeStage = nil
            startingWrite = false
        }
        do {
            _ = try await client.changeSetting(setting, to: value, progress: stageUpdater())
            recordingNotResumed = false
        } catch SettingChangeError.resumeFailed {
            recordingNotResumed = true
            settingError = ErrorText.describe(SettingChangeError.resumeFailed)
        } catch {
            settingError = "設定沒有改:\(ErrorText.describe(error))"
        }
        var failures: [String] = []
        _ = await readSettings(client: client, failures: &failures) // show what the recorder really has
    }

    private func stageUpdater() -> @Sendable (SettingChangeStep) -> Void {
        let me = WeakStatus(self)
        return { step in Task { @MainActor in me.value?.writeStage = step } }
    }

    /// The "再試恢復錄影" button: only the recovery. Sends no write when the recorder is already recording.
    func resumeRecording(client: RX5Client, blockedReason: String?) async {
        guard !isWriting else { return }
        if let blockedReason {
            settingError = blockedReason
            return
        }
        startingWrite = true
        settingError = nil
        let background = BackgroundWork(name: "rx5.resumeRecording")
        defer {
            background.end()
            writeStage = nil
            startingWrite = false
        }
        do {
            try await client.resumeRecording(progress: stageUpdater())
            recordingNotResumed = false
        } catch {
            settingError = ErrorText.describe(error)
        }
        var failures: [String] = []
        _ = await readSettings(client: client, failures: &failures)
    }

    private func setPrefersStacked(_ value: Bool) {
        prefersStacked = value
        UserDefaults.standard.set(value, forKey: Self.stackedKey)
    }

    // MARK: settings screen

    /// 3014, 3017 and 3012 once (on appear and pull to refresh).
    func loadSettings(client: RX5Client) async {
        guard !isLoadingSettings else { return }
        isLoadingSettings = true
        defer { isLoadingSettings = false }
        var failures: [String] = []
        if await readSettings(client: client, failures: &failures) == false { return }
        settingsError = failures.first
        if await readFreeSpace(client: client, failures: &failures) == false { return }
        do {
            let response = try await client.function(.firmwareVersion)
            if let string = response.string, !string.isEmpty { firmwareString = string }
        } catch {
            // Firmware falls back to the connect fingerprint; nothing else depends on 3012.
        }
    }

    // MARK: reads

    /// Returns false when cancelled.
    private func readSettings(client: RX5Client, failures: inout [String]) async -> Bool {
        do {
            settings = try await client.settings()
        } catch is CancellationError {
            return false
        } catch {
            failures.append(ErrorText.describe(error))
        }
        return true
    }

    /// Returns false when cancelled.
    private func readFreeSpace(client: RX5Client, failures: inout [String]) async -> Bool {
        do {
            let response = try await client.function(.freeSpaceBytes)
            freeBytes = response.intValue
        } catch is CancellationError {
            return false
        } catch {
            failures.append(ErrorText.describe(error))
        }
        return true
    }
}

/// One setting as shown: the label text and, when the mapping is not verified, a note (推測 / 未知對照).
struct SettingDisplay: Equatable {
    var text: String
    var note: String?

    static let unknown = SettingDisplay(text: "—")
}

/// Maps raw 3014 values to labels. Mappings marked 推測 come from PROTOCOL.md and are not verified.
struct RecorderSettingsReadout {
    let values: [String: String]

    private func int(_ key: String) -> Int? { values[key].flatMap { Int($0) } }

    /// 2003: 0 關, 1 3 分鐘, 2 5 分鐘, 3 10 分鐘 (inferred from file-name spacing and the vendor table).
    var loop: SettingDisplay {
        guard let raw = int("2003") else { return .unknown }
        switch raw {
        case 0: return SettingDisplay(text: "關", note: "推測")
        case 1: return SettingDisplay(text: "3 分鐘", note: "推測")
        case 2: return SettingDisplay(text: "5 分鐘", note: "推測")
        case 3: return SettingDisplay(text: "10 分鐘", note: "推測")
        default: return SettingDisplay(text: "值 \(raw)", note: "未知對照")
        }
    }

    /// Segment length for the live screen's "這段已錄" bar (nil when off or unknown).
    var loopSeconds: Int? {
        switch int("2003") {
        case 1: return 180
        case 2: return 300
        case 3: return 600
        default: return nil
        }
    }

    /// 2011: 0 and 1 were applied with recording stopped; the labels 關 / 低 / 中 / 高 are a guess (推測),
    /// and 2 / 3 were never written in the field.
    var gSensor: SettingDisplay {
        guard let raw = int("2011") else { return .unknown }
        guard let label = Self.gSensorLabels[raw] else { return SettingDisplay(text: "值 \(raw)", note: "未知對照") }
        return SettingDisplay(text: label, note: "推測")
    }

    static let gSensorLabels = [0: "關", 1: "低", 2: "中", 3: "高"]

    /// 3007: 0 不關, 1/2/3 = 3/5/10 分鐘. Written in the field: 0 and 3 only; 1 and 2 come from the
    /// recorder's own menu (未驗證).
    var autoPowerOff: SettingDisplay {
        guard let raw = int("3007") else { return .unknown }
        guard let label = Self.autoPowerOffLabels[raw] else { return SettingDisplay(text: "值 \(raw)", note: "未知對照") }
        return SettingDisplay(text: label, note: raw == 1 || raw == 2 ? "未驗證" : nil)
    }

    static let autoPowerOffLabels = [0: "不關", 1: "3 分鐘", 2: "5 分鐘", 3: "10 分鐘"]
    static let loopLabels = [1: "3 分鐘", 2: "5 分鐘", 3: "10 分鐘"]

    /// On/off settings (2007 錄音, 2004 WDR, 2008 日期浮水印, 2012 開機錄影, 2006 移動偵測): 1 開, 0 關.
    func isOn(_ key: String) -> Bool? {
        switch int(key) {
        case 1: return true
        case 0: return false
        default: return nil
        }
    }

    /// 3028: 0 只有前, 1 只有後, 2 前大後小, 3 後大前小 (verified against the live picture).
    var screenLayout: ScreenLayout? { int("3028").flatMap(ScreenLayout.init(rawValue:)) }
}

enum ScreenLayout: Int, CaseIterable, Identifiable {
    case frontOnly = 0, rearOnly = 1, frontLarge = 2, rearLarge = 3

    var id: Int { rawValue }

    var liveLayout: LiveLayout { LiveLayout(rawValue: rawValue)! }
}

extension RecorderStatus {
    /// `V3.19` from the 3012 string, else the version in the connect fingerprint.
    static func firmwareVersion(from string: String?, fingerprint: String?) -> String? {
        for candidate in [string, fingerprint].compactMap({ $0 }) {
            if let range = candidate.range(of: "V[0-9]+(\\.[0-9]+)+", options: .regularExpression) {
                return String(candidate[range])
            }
        }
        return string ?? fingerprint
    }
}

/// Lets a `@Sendable` Kit callback reach the (main-actor) status object without capturing it strongly.
private final class WeakStatus: @unchecked Sendable {
    weak var value: RecorderStatus?
    init(_ value: RecorderStatus) { self.value = value }
}

/// Keeps a background task alive while a recorder write flow runs; ends it when done or when iOS says time
/// is up (the marker in RX5Kit then lets the next connection notice an unfinished recovery).
@MainActor
private final class BackgroundWork {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// The unfinished-write marker, kept in UserDefaults so it survives the app being killed.
struct UserDefaultsWriteMarker: WriteMarkerStore {
    private static let key = "rx5.write.inProgress"
    func isSet() -> Bool { UserDefaults.standard.bool(forKey: Self.key) }
    func set(_ value: Bool) { UserDefaults.standard.set(value, forKey: Self.key) }
}
