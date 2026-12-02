import RX5Kit
import SwiftUI
import UIKit

struct SettingsRoute: Hashable {}

/// 記錄器設定: current values from 3014 mapped to labels. The picture layout (3028) changes through
/// `RecorderStatus.selectViewMode`; seven recording settings (approved 2026-11-25) through
/// `RecorderStatus.changeSetting`, which stops recording, writes, reads back and resumes. WDR (the
/// recorder ignores it) and the clock stay disabled.
struct SettingsView: View {
    /// The live frame behind the page (observed by the background only, so the page is not redrawn every second).
    let backdrop: BackdropFrame

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var recorder: RecorderStatus
    @EnvironmentObject private var downloads: DownloadCenter

    /// Like every other recorder poll, settings reads wait while reconnecting or while a download runs.
    private var canRead: Bool {
        !app.isReconnecting && !downloads.isBusy
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RX.Space.s14) {
                if recorder.recordingNotResumed { RecordingNotResumedCard() }
                GlassNotice(text: "改錄影設定時,記錄器會先停錄、改完再恢復,約 20 秒沒有錄影。")
                if let stage = recorder.writeStage {
                    GlassNotice(text: "請留在記錄器的 Wi-Fi,不要關掉 App,約 20 秒。", title: Self.stageText(stage))
                } else if let error = recorder.settingError {
                    GlassNotice(text: error, tone: .danger)
                }
                content
            }
            .padding(.horizontal, RX.Space.gutter)
            .padding(.top, RX.Space.s4)
            .padding(.bottom, 40)
        }
        .refreshable {
            if canRead { await recorder.loadSettings(client: app.client) }
        }
        .glassBackdropFrame(backdrop)
        .hidesSystemBars()
        .statusBanners()
        .backButtonHeader("返回即時畫面", title: "記錄器設定")
        // Reads on appear, and again once a download or a reconnect ends (cancelled if one starts).
        .task(id: canRead) {
            if canRead { await recorder.loadSettings(client: app.client) }
        }
    }

    private static func stageText(_ stage: SettingChangeStep) -> String {
        switch stage {
        case .stopping: return "停錄中…"
        case .writing: return "寫入中…"
        case .resuming: return "恢復錄影中…"
        }
    }

    private var blockReason: String? { app.writeBlockReason(downloadsBusy: downloads.isBusy) }

    /// Rows change only while recording (the flow starts from "recording"), with nothing else writing.
    private var canChange: Bool {
        !recorder.isWriting && blockReason == nil && recorder.isRecording == true
    }

    private func change(_ setting: RecorderSetting, to value: Int) {
        Task {
            await recorder.changeSetting(setting, to: value, client: app.client, blockedReason: blockReason)
        }
    }

    @ViewBuilder
    private var content: some View {
        if recorder.settings == nil {
            if let error = recorder.settingsError, !recorder.isLoadingSettings {
                StateView(icon: .symbol("exclamationmark.triangle", tint: RX.dangerText),
                          title: "讀不到記錄器設定", message: error,
                          actionTitle: "重新讀取", action: reload)
            } else if app.isReconnecting, !recorder.isLoadingSettings {
                StateView(icon: .symbol("wifi.exclamationmark", tint: RX.warnText),
                          title: "還沒讀到記錄器設定", message: "連線恢復後按「重新讀取」。",
                          actionTitle: "重新讀取", action: reload)
            } else if downloads.isBusy, !recorder.isLoadingSettings {
                StateView(icon: .symbol("arrow.down.circle", tint: RX.accent),
                          title: "下載中,設定稍後再讀。", message: "頻寬讓給下載,下載完會自動讀取。")
            } else {
                StateView(icon: .progress, title: "讀取記錄器設定中…", message: "只讀取目前的設定,不會改任何東西。")
            }
        } else {
            let readout = recorder.readout
            if downloads.isBusy {
                GlassNotice(text: "下載中,設定稍後再讀。")
            } else if let error = recorder.settingsError {
                GlassNotice(text: "重新讀取失敗:\(error)。下拉再試一次。", tone: .danger)
            }
            if recorder.isRecording == false, !recorder.isWriting {
                GlassNotice(text: "記錄器目前不在錄影,錄影設定先不能改。")
            }
            SectionLabel("即時畫面")
            LayoutCard(current: recorder.viewMode, isSwitching: recorder.isWriting,
                       note: recorder.layoutError) { mode in
                Task {
                    await recorder.selectViewMode(mode, client: app.client,
                                                  blockedReason: blockReason)
                }
            }
            SectionLabel("錄影")
            recordingGroup(readout)
            SectionLabel("系統")
            systemGroup(readout)
            Text(footer)
                .rxFont(RX.caption)
                .foregroundStyle(RX.textSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, RX.Space.s4)
        }
    }

    private func recordingGroup(_ readout: RecorderSettingsReadout) -> some View {
        let enabled = canChange
        return SettingsGroup {
            MenuRow(title: "循環錄影", subtitle: "每段影片長度,卡滿時覆蓋最舊的", value: readout.loop, isEnabled: enabled,
                    options: RecorderSettingsReadout.loopLabels.sorted { $0.key < $1.key }
                        .map { SettingOption(value: $0.key, label: "\($0.value)(推測)") },
                    current: Int(recorder.settings?["2003"] ?? "")) { change(.loopLength, to: $0) }
            MenuRow(title: "碰撞偵測(G-sensor)", subtitle: "偵測到撞擊時鎖定影片", value: readout.gSensor, isEnabled: enabled,
                    options: RecorderSettingsReadout.gSensorLabels.sorted { $0.key < $1.key }
                        .map { SettingOption(value: $0.key, label: "\($0.value)(推測)") },
                    current: Int(recorder.settings?["2011"] ?? "")) { change(.gSensor, to: $0) }
            SwitchRow(title: "錄音", isOn: readout.isOn("2007"), isEnabled: enabled) { change(.audio, to: $0 ? 1 : 0) }
            SwitchRow(title: "寬動態(WDR)", subtitle: "這台記錄器不接受修改(實測)", isOn: readout.isOn("2004"),
                      isEnabled: false, disabledHint: "這台記錄器不接受修改") { _ in }
            SwitchRow(title: "日期浮水印", isOn: readout.isOn("2008"), isEnabled: enabled) { change(.dateStamp, to: $0 ? 1 : 0) }
            SwitchRow(title: "開機自動錄影", isOn: readout.isOn("2012"), isEnabled: enabled) { change(.bootRecord, to: $0 ? 1 : 0) }
            SwitchRow(title: "移動偵測", subtitle: "停車時畫面有動靜才錄", isOn: readout.isOn("2006"), isLast: true,
                      isEnabled: enabled) { change(.motionDetect, to: $0 ? 1 : 0) }
        }
    }

    private func systemGroup(_ readout: RecorderSettingsReadout) -> some View {
        SettingsGroup {
            ClockRow()
            MenuRow(title: "自動關機", value: readout.autoPowerOff, isEnabled: canChange,
                    options: RecorderSettingsReadout.autoPowerOffLabels.sorted { $0.key < $1.key }
                        .map { SettingOption(value: $0.key, label: $0.value + ($0.key == 1 || $0.key == 2 ? "(未驗證)" : "")) },
                    current: Int(recorder.settings?["3007"] ?? "")) { change(.autoPowerOff, to: $0) }
            FirmwareRow(version: RecorderStatus.firmwareVersion(from: recorder.firmwareString, fingerprint: app.firmware),
                        full: recorder.firmwareString ?? app.firmware)
        }
    }

    private var footer: String {
        let suffix = "格式化與韌體更新不在 App 裡提供。"
        guard let free = recorder.freeBytes else { return suffix }
        return "記憶卡剩 \(Format.bytes(free)) 可用。\(suffix)"
    }

    private func reload() {
        guard !downloads.isBusy else { return }
        Task { await recorder.loadSettings(client: app.client) }
    }
}

// MARK: - Groups and rows

private struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .padding(.horizontal, RX.Space.s16)
        .padding(.vertical, RX.Space.s2)
        .glass(.card, cornerRadius: RX.Radius.card)
    }
}

/// Title (and optional subtitle) on the left, something on the right, 56pt minimum, hairline below.
private struct RowFrame<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var isLast = false
    @ViewBuilder let trailing: Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RX.Space.s8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RX.Space.s12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .rxFont(RX.row)
                    .foregroundStyle(RX.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .rxFont(RX.caption)
                        .foregroundStyle(RX.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, RX.Space.s10)
        .frame(minHeight: 56)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(RX.divider).frame(height: 1)
            }
        }
    }
}

struct SettingOption: Identifiable {
    let value: Int
    let label: String
    var id: Int { value }
}

/// A picker-style row: the current value, the 推測 note, and a menu of the allowed values.
private struct MenuRow: View {
    let title: String
    var subtitle: String?
    let value: SettingDisplay
    var isLast = false
    let isEnabled: Bool
    let options: [SettingOption]
    let current: Int?
    let choose: (Int) -> Void

    var body: some View {
        Menu {
            ForEach(options) { option in
                Button {
                    if option.value != current { choose(option.value) }
                } label: {
                    if option.value == current {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            RowFrame(title: title, subtitle: subtitle, isLast: isLast) {
                HStack(spacing: RX.Space.s6) {
                    if let note = value.note {
                        NoteTag(text: note)
                    }
                    Text(value.text)
                        .rxFont(RX.rowValue)
                        .foregroundStyle(RX.textSecondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(RX.textQuiet.opacity(isEnabled ? 1 : 0.5))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .disabled(!isEnabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.map { "\(title),\($0)" } ?? title)
        .accessibilityValue(value.note.map { "\(value.text),\($0)" } ?? value.text)
        .accessibilityHint(isEnabled ? "開啟選單修改,會暫停錄影約 20 秒" : "現在不能修改")
    }
}

/// On/off setting. A switch the user can flip when `isEnabled`; an unknown value shows a dash instead.
private struct SwitchRow: View {
    let title: String
    var subtitle: String?
    let isOn: Bool?
    var isLast = false
    let isEnabled: Bool
    var disabledHint = "現在不能修改"
    let change: (Bool) -> Void

    var body: some View {
        RowFrame(title: title, subtitle: subtitle, isLast: isLast) {
            if let isOn {
                Toggle(title, isOn: Binding(get: { isOn }, set: { change($0) }))
                    .labelsHidden()
                    .tint(RX.switchOn)
                    .disabled(!isEnabled)
            } else {
                Text("—")
                    .rxFont(RX.rowValue)
                    .foregroundStyle(RX.textSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.map { "\(title),\($0)" } ?? title)
        .accessibilityValue(isOn.map { $0 ? "開" : "關" } ?? "讀不到")
        .accessibilityHint(isEnabled ? "切換會暫停錄影約 20 秒" : disabledHint)
        .accessibilityAddTraits(isEnabled && isOn != nil ? .isButton : [])
        .accessibilityAction { if isEnabled, let isOn { change(!isOn) } }
    }
}

/// The recorder clock cannot be read with the allowed commands, so this row only explains that.
private struct ClockRow: View {
    var body: some View {
        RowFrame(title: "記錄器時間", subtitle: "App 目前讀不到記錄器的時間") {
            Button("同步手機時間") {}
                .buttonStyle(GlassButtonStyle(height: 36))
                .fixedSize()
                .disabled(true)
                .accessibilityHint("目前只能查看")
        }
    }
}

private struct FirmwareRow: View {
    let version: String?
    let full: String?

    var body: some View {
        RowFrame(title: "韌體", isLast: true) {
            Text(version ?? "—")
                .rxFont(RX.meta)
                .foregroundStyle(RX.textSecondary)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("韌體")
        .accessibilityValue(full ?? version ?? "讀不到")
    }
}

private struct NoteTag: View {
    let text: String

    var body: some View {
        Text(text)
            .rxFont(RX.pillSmall)
            .foregroundStyle(RX.warnText)
            .padding(.horizontal, RX.Space.s6)
            .padding(.vertical, 2)
            .background(Capsule().fill(RX.warn.opacity(0.16)))
            .lineLimit(1)
    }
}

// MARK: - Screen layout (3028)

private struct LayoutCard: View {
    let current: LiveViewMode?
    let isSwitching: Bool
    let note: String?
    let select: (LiveViewMode) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: RX.Space.s8),
                            count: dynamicTypeSize.isAccessibilitySize ? 2 : LiveViewMode.allCases.count)
        VStack(alignment: .leading, spacing: RX.Space.s12) {
            Text("畫面配置")
                .rxFont(RX.rowStrong)
                .foregroundStyle(RX.textPrimary)
            LazyVGrid(columns: columns, spacing: RX.Space.s8) {
                ForEach(LiveViewMode.allCases, id: \.self) { mode in
                    LayoutOption(mode: mode, isSelected: mode == current,
                                 isEnabled: current != nil && !isSwitching) { select(mode) }
                }
            }
            if let text = isSwitching ? "切換中…" : note ?? (current == nil ? "讀不到目前的畫面配置。" : nil) {
                Text(text)
                    .rxFont(RX.caption)
                    .foregroundStyle(note != nil && !isSwitching ? RX.warnText : RX.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(RX.Space.s14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(.card, cornerRadius: RX.Radius.card)
    }
}

private struct LayoutOption: View {
    let mode: LiveViewMode
    let isSelected: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RX.Radius.option, style: .continuous)
        Button {
            if !isSelected { action() }
        } label: {
            VStack(spacing: RX.Space.s6) {
                ModeIcon(mode: mode, size: CGSize(width: 36, height: 22))
                    .opacity(isSelected ? 1 : 0.6)
                Text(mode.shortLabel)
                    .rxFont(isSelected ? RXFont(11, .bold, .caption2) : RXFont(11, .semibold, .caption2))
                    .foregroundStyle(isSelected ? RX.textPrimary : RX.textSoft)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: RX.minTarget)
            .padding(.vertical, RX.Space.s10)
            .padding(.horizontal, 2)
            .background(shape.fill(isSelected ? RX.accent.opacity(0.16) : .clear))
            .overlay(shape.strokeBorder(isSelected ? RX.accent : Color.white.opacity(0.12), lineWidth: isSelected ? 1.5 : 1))
        }
        .buttonStyle(CardButtonStyle())
        .disabled(!isEnabled && !isSelected)
        .accessibilityLabel(mode.longLabel)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

#Preview("Settings rows") {
    ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            GlassNotice(text: "改錄影設定時,記錄器會先停錄、改完再恢復,約 20 秒沒有錄影。")
            LayoutCard(current: .frontLarge, isSwitching: false, note: nil) { _ in }
            SettingsGroup {
                MenuRow(title: "循環錄影", subtitle: "每段影片長度,卡滿時覆蓋最舊的",
                        value: SettingDisplay(text: "3 分鐘", note: "推測"), isEnabled: true,
                        options: [SettingOption(value: 1, label: "3 分鐘(推測)")], current: 1) { _ in }
                SwitchRow(title: "錄音", isOn: true, isEnabled: true) { _ in }
                SwitchRow(title: "移動偵測", subtitle: "停車時畫面有動靜才錄", isOn: false, isLast: true, isEnabled: true) { _ in }
            }
        }
        .padding(18)
    }
    .glassBackdrop(nil)
}
