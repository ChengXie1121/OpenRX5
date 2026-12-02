import Foundation

/// Lets only one recorder write flow (`changeSetting`, `switchLiveLayout`, `resumeRecording`) run at a time.
/// A second caller gets `SettingChangeError.busy` at once and sends nothing. The flag is cleared only when
/// the running flow has finished (success or error), never because a caller was cancelled.
actor RecorderWriteGate {
    private(set) var isBusy = false
    private var onChange: (@Sendable (Bool) -> Void)?

    func setHandler(_ handler: (@Sendable (Bool) -> Void)?) {
        onChange = handler
        handler?(isBusy)
    }

    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        guard !isBusy else { throw SettingChangeError.busy }
        isBusy = true
        onChange?(true)
        defer {
            isBusy = false
            onChange?(false)
        }
        return try await body()
    }
}

/// Remembers "recording was stopped by this app and not yet confirmed running again", so a kill or a crash
/// in the middle of `changeSetting` is noticed at the next connection. The app backs it with UserDefaults.
public protocol WriteMarkerStore: Sendable {
    func isSet() -> Bool
    func set(_ value: Bool)
}

public final class InMemoryWriteMarkerStore: WriteMarkerStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init() {}

    public func isSet() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    public func set(_ value: Bool) { lock.lock(); self.value = value; lock.unlock() }
}
