import CoreGraphics
import Foundation

/// 3028: which camera the MJPEG stream shows (PROTOCOL.md section 0, verified on the device 2026-11-16).
public enum LiveLayout: Int, CaseIterable, Sendable {
    case frontOnly = 0
    case rearOnly = 1
    /// Front full frame with the rear camera inset in the top-left corner.
    case frontLarge = 2
    /// Rear full frame with the front camera inset in the top-left corner.
    case rearLarge = 3

    /// Where the small picture sits in a picture-in-picture frame: the top-left quarter.
    /// Measured on field captures of mode 2 and mode 3 (tests use Fixtures/mjpeg_now.jpg), both
    /// 640×360 with the inset exactly at (0, 0, 320, 180).
    public static func insetRect(frameWidth: Int, frameHeight: Int) -> CGRect {
        CGRect(x: 0, y: 0, width: frameWidth / 2, height: frameHeight / 2)
    }
}

/// A recording setting the app may change (Cheng approved 2026-11-25). Every one was verified to take
/// effect only while recording is stopped (PROTOCOL.md section 0, W6 and W7); sent while recording, the
/// recorder answers Status 0 and silently ignores it.
public enum RecorderSetting: Int, CaseIterable, Sendable {
    /// Segment length. 0 (loop recording off) is not allowed: a full card would stop recording.
    case loopLength = 2003
    /// G-sensor (collision lock) sensitivity.
    case gSensor = 2011
    case audio = 2007
    case dateStamp = 2008
    case bootRecord = 2012
    case motionDetect = 2006
    case autoPowerOff = 3007

    /// The values the app may send. Anything else is refused before a single request goes out.
    public var allowedValues: [Int] {
        switch self {
        case .loopLength: return [1, 2, 3]
        // Only 0 and 1 were seen to apply with recording stopped; 2 and 3 are untested (未驗證).
        case .gSensor: return [0, 1, 2, 3]
        case .audio, .dateStamp, .bootRecord, .motionDetect: return [0, 1]
        // 0 and 3 were applied in the field; 1 and 2 come from the recorder's 3031 menu (未驗證).
        case .autoPowerOff: return [0, 1, 2, 3]
        }
    }

    /// The key of this setting in 3014.
    public var key: String { String(rawValue) }
}

/// The only commands that change device state. Closed on purpose. Approved: 3028 (2026-11-17);
/// 2001 (start / stop recording), 3001 par=1 (back to recording mode) and the seven `RecorderSetting`s
/// (2026-11-25). Everything else (time, WDR 2004, resolution, 2015, delete, format, firmware) is absent.
public enum WriteCommand: Sendable, Equatable {
    case liveLayout(LiveLayout)
    case setting(RecorderSetting, Int)
    /// 2001: par 1 starts, par 0 stops recording.
    case recording(Bool)
    /// 3001 par=1: recording mode (does not start recording by itself).
    case recordMode

    public var number: Int {
        switch self {
        case .liveLayout: return 3028
        case .setting(let setting, _): return setting.rawValue
        case .recording: return 2001
        case .recordMode: return 3001
        }
    }

    var parameter: Int {
        switch self {
        case .liveLayout(let layout): return layout.rawValue
        case .setting(_, let value): return value
        case .recording(let on): return on ? 1 : 0
        case .recordMode: return 1
        }
    }
}

/// Why a layout switch did not happen or could not be confirmed.
public enum LayoutSwitchError: Error, Equatable {
    /// 3037 was not 1 (recording mode); 3028 was only tested in recording mode, so nothing was sent.
    case notInRecordingMode(workMode: Int64?)
    /// 3028 answered Status 0, but 3014 still did not report the new value when the wait ran out.
    case notApplied(requested: LiveLayout, reported: String?)
}
