import Foundation

/// The only commands RX5Kit can ever send to the recorder's `?custom=1&cmd=` endpoint.
///
/// The set is closed on purpose: every case is a read-only query verified on a real device
/// (PROTOCOL.md section 0). There is no `par` / `str` support anywhere in the package, so none of
/// these can change device state. Adding a case must keep it read-only
/// and be verified on a device first; 2019 and 3029 are deliberately absent. Approved writes live in `WriteCommand`.
public enum ReadCommand: String, CaseIterable, Sendable {
    case heartbeat = "3016"
    /// Firmware fingerprint, compared against `RX5Fingerprint.prefix`.
    case firmwareFingerprint = "8005"
    case firmwareVersion = "3012"
    /// Work mode; 1 while recording, 3 in playback (semantics partly inferred).
    case workMode = "3037"
    case allSettings = "3014"
    case fileList = "3015"
    case freeSpaceBytes = "3017"
    /// Probably seconds recorded in the current segment (inferred, not verified).
    case recordedSeconds = "2016"
    /// Remaining recordable seconds (inferred from matching numbers).
    case remainingRecordSeconds = "2009"
    /// SD card state; the meaning of 33 is unknown.
    case sdCardStatus = "3024"
    case batteryLevel = "3019"

    public var number: Int { Int(rawValue)! }
}

public enum RX5Fingerprint {
    /// Prefix of the 8005 `<String>` that the vendor apps also check.
    public static let prefix = "*LZXA221_935H_V1.05-WZX_456#_MODIFY*"

    public static func matches(_ fingerprint: String) -> Bool {
        fingerprint.hasPrefix(prefix)
    }
}
