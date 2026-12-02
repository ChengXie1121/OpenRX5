import RX5Kit
import SwiftUI

extension LiveViewMode {
    var shortLabel: String {
        switch self {
        case .frontLarge: return "前大後小"
        case .rearLarge: return "後大前小"
        case .stacked: return "上前下後"
        case .frontOnly: return "只有前"
        case .rearOnly: return "只有後"
        }
    }

    var longLabel: String {
        switch self {
        case .frontLarge: return "前鏡頭大・後鏡頭小"
        case .rearLarge: return "後鏡頭大・前鏡頭小"
        case .stacked: return "上面前鏡頭・下面後鏡頭"
        case .frontOnly: return "只有前鏡頭"
        case .rearOnly: return "只有後鏡頭"
        }
    }
}

/// The glass bar under the live picture: one tap switches the view mode. Writes go through
/// `RecorderStatus.selectViewMode`, the same path as the settings card.
struct LiveModeBar: View {
    let isRunning: Bool

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var downloads: DownloadCenter
    @EnvironmentObject private var recorder: RecorderStatus
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var pill

    var body: some View {
        VStack(alignment: .leading, spacing: RX.Space.s8) {
            let columns = Array(repeating: GridItem(.flexible(), spacing: RX.Space.s4),
                                count: dynamicTypeSize.isAccessibilitySize ? 3 : LiveViewMode.allCases.count)
            LazyVGrid(columns: columns, spacing: RX.Space.s4) {
                ForEach(LiveViewMode.allCases, id: \.self) { mode in
                    item(mode)
                }
            }
            .padding(6)
            .glass(.chrome, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .glassControlGroup()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("畫面配置")
            if let note {
                Text(note)
                    .rxFont(RX.caption)
                    .foregroundStyle(recorder.layoutError == nil ? RX.textSecondary : RX.warnText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, RX.Space.s4)
            }
        }
    }

    private var note: String? {
        if recorder.isSwitchingLayout { return "切換中…" }
        if recorder.gateBusy { return "記錄器正在改設定,先不切換。" }
        if let error = recorder.layoutError { return error }
        if recorder.viewMode == .stacked { return "上前下後由 App 切開子母畫面:後鏡頭只有 320×180,前鏡頭左上角會被遮住。" }
        return nil
    }

    private var disabled: Bool {
        !isRunning || recorder.isWriting || recorder.viewMode == nil
    }

    private func item(_ mode: LiveViewMode) -> some View {
        let selected = recorder.viewMode == mode
        return Button {
            guard !selected else { return }
            Task {
                await recorder.selectViewMode(mode, client: app.client,
                                              blockedReason: app.writeBlockReason(downloadsBusy: downloads.isBusy))
            }
        } label: {
            VStack(spacing: RX.Space.s4) {
                ModeIcon(mode: mode, size: CGSize(width: 30, height: 18))
                    .opacity(selected ? 1 : 0.65)
                Text(mode.shortLabel)
                    .rxFont(selected ? RXFont(11, .bold, .caption2) : RXFont(11, .semibold, .caption2))
                    .foregroundStyle(selected ? Color.white : RX.textSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.white.opacity(0.20))
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .disabled(disabled && !selected)
        .accessibilityLabel(mode.longLabel)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .animation(.easeInOut(duration: RX.Motion.fast), value: selected)
    }
}

/// Sketch of a view mode: white = front, blue = rear.
struct ModeIcon: View {
    let mode: LiveViewMode
    var size = CGSize(width: 44, height: 26)

    private let front = Color.white.opacity(0.35)
    private let rear = RX.accent.opacity(0.45)

    var body: some View {
        Group {
            if mode == .stacked {
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(front)
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(rear)
                }
            } else {
                RoundedRectangle(cornerRadius: size.height * 0.2, style: .continuous)
                    .fill(mode == .rearOnly || mode == .rearLarge ? rear : front)
                    .overlay(alignment: .topLeading) {
                        if mode == .frontLarge || mode == .rearLarge {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(mode == .frontLarge ? RX.accent : Color.white.opacity(0.7))
                                .frame(width: size.width * 0.38, height: size.height * 0.4)
                                .padding(size.height * 0.11)
                        }
                    }
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}
