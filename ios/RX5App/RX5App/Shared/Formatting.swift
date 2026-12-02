import Foundation
import RX5Kit

/// Display formatting. The recorder's clock is shown exactly as recorded, in Taiwan style.
nonisolated enum Format {
    private static let locale = Locale(identifier: "zh_TW")

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// `11月16日 週一 08:07`
    static func start(_ date: Date) -> String {
        date.formatted(.dateTime.locale(locale).month().day().weekday(.abbreviated).hour().minute())
    }

    /// `11月16日` (short, for inline navigation titles).
    static func shortDay(_ date: Date) -> String {
        date.formatted(.dateTime.locale(locale).month().day())
    }

    /// `2026年11月16日 週一`
    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.locale(locale).year().month().day().weekday(.abbreviated))
    }

    static func fullTime(_ date: Date) -> String {
        date.formatted(.dateTime.locale(locale).year().month().day().hour().minute().second())
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    /// `08:07` (24-hour, recorder clock as recorded).
    static func clock(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// `08:07:12`
    static func clockSeconds(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    /// Measured transfer speed of the recorder (about 1.2 MB/s); every estimate built on it says "約".
    static let estimatedBytesPerSecond: Double = 1_200_000

    /// `約剩 3 分 35 秒` / `不到 1 分鐘`, estimated at 1.2 MB/s.
    static func remaining(_ bytes: Int64) -> String {
        let seconds = Int((Double(max(bytes, 0)) / estimatedBytesPerSecond).rounded())
        guard seconds >= 60 else { return "不到 1 分鐘" }
        return "約剩 \(seconds / 60) 分 \(seconds % 60) 秒"
    }

    /// `1.2 MB/s`
    static func speed(_ bytesPerSecond: Double) -> String {
        "\(bytes(Int64(bytesPerSecond.rounded())))/s"
    }

    /// `今天 08:07:36` / `昨天 22:42:31` / `11月14日 08:07:36` (recorder clock as recorded).
    static func relativeDayClock(_ date: Date) -> String {
        let calendar = Calendar.current
        let day: String
        if calendar.isDateInToday(date) {
            day = "今天"
        } else if calendar.isDateInYesterday(date) {
            day = "昨天"
        } else {
            day = shortDay(date)
        }
        return "\(day) \(clockSeconds(date))"
    }

    /// `02:56` (minutes:seconds of the segment being recorded).
    static func minutesSeconds(_ seconds: Int) -> String {
        let value = max(seconds, 0)
        return String(format: "%02d:%02d", value / 60, value % 60)
    }

    /// `2:33` (length of a recording segment).
    static func clipLength(_ seconds: TimeInterval) -> String {
        let value = Int(seconds.rounded())
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    /// `1 分 02 秒` / `35 秒` (length of a downloaded video).
    static func videoLength(_ seconds: Double) -> String {
        let value = Int(seconds.rounded())
        guard value >= 60 else { return "\(value) 秒" }
        return String(format: "%d 分 %02d 秒", value / 60, value % 60)
    }

    /// `2 分 56 秒` for VoiceOver.
    static func spokenDuration(_ seconds: Int) -> String {
        let value = max(seconds, 0)
        guard value >= 60 else { return "\(value) 秒" }
        return "\(value / 60) 分 \(value % 60) 秒"
    }

    /// `約 2 小時 22 分` / `約 35 分` (2009 remaining recordable time).
    static func recordable(_ seconds: Int) -> String {
        let minutes = max(seconds, 0) / 60
        guard minutes >= 60 else { return "約 \(minutes) 分" }
        return "約 \(minutes / 60) 小時 \(minutes % 60) 分"
    }

    /// `("27.4", "GB")` for the big free-space number.
    static func gigabytesParts(_ count: Int64) -> (number: String, unit: String) {
        let value = Double(max(count, 0))
        if value >= 1_000_000_000 {
            return (String(format: "%.1f", value / 1_000_000_000), "GB")
        }
        return (String(format: "%.0f", value / 1_000_000), "MB")
    }
}

extension Lens {
    var label: String { self == .front ? "前" : "後" }
}
