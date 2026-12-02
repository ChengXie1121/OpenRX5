import Foundation

/// Where a setting change is, for the app's progress text.
public enum SettingChangeStep: Sendable, Equatable {
    case stopping, writing, resuming
}

public enum SettingChangeError: Error, Equatable {
    /// Another write flow (setting, layout or resume) is still running; nothing was sent.
    case busy
    /// The flow starts only from "recording" (3037 == 1 and 3014 2016 == 1); nothing was sent.
    case notRecording(workMode: Int64?, recordingFlag: String?)
    /// The value is not in `RecorderSetting.allowedValues`; nothing was sent.
    case invalidValue(RecorderSetting, Int)
    /// 2001 par=0 was not confirmed by 3014 in time. The setting was not written; recording was checked
    /// (and restored if it had stopped).
    case stopNotConfirmed
    /// The write was answered Status 0 but 3014 never showed the value. Recording was restored.
    case notApplied(setting: RecorderSetting, reported: String?)
    /// Recording could not be confirmed running again within the budget. Takes priority over every other
    /// error: the recorder may be left not recording.
    case resumeFailed
}

/// Waits and limits of the stop → write → resume flow. `live` is what the app uses; tests shrink them.
///
/// Worst case of one `changeSetting`: two preflight reads (8 s each) + 2001 par=0 (8 s) + 10 s stop
/// confirmation + one setting write (8 s) + 5 s read-back + the 60 s recovery budget (the last read or
/// write inside it may overrun by its own timeout, at most 20 s), so well under three minutes.
public struct SettingWriteTimings: Sendable {
    public var stopConfirm: Duration = .seconds(10)
    public var pollInterval: Duration = .milliseconds(500)
    public var applyConfirm: Duration = .seconds(5)
    /// Same as RECOVERY_BUDGET_S in tools/rx5_field_test.py.
    public var resumeBudget: Duration = .seconds(60)
    /// After 3001 / 2001 and between the 2016 counter samples (field flow: 3 s).
    public var settle: Duration = .seconds(3)
    /// Reads inside the recovery (RECOVERY_CALL_TIMEOUT_S).
    public var recoveryReadTimeout: TimeInterval = 5
    /// Writes inside the recovery (SLOW_TIMEOUT_S), never above the remaining budget (at least 3 s).
    public var recoveryWriteTimeout: TimeInterval = 20

    public static let live = SettingWriteTimings()

    public init() {}
}

extension RX5Client {
    /// Changes one recording setting the way it was proven to work in the field (W6, W7): the recorder
    /// ignores settings while recording, so recording is stopped (2001 par=0), the value written and read
    /// back from 3014, then recording is resumed (3001 par=1, 2001 par=1) and confirmed.
    ///
    /// - Returns: false when 3014 already had the value (nothing was written).
    /// - The recovery always runs once recording was stopped, whatever happened in between, and a recovery
    ///   that fails is reported as `resumeFailed`, ahead of any other error. The whole flow runs in its own
    ///   unstructured `Task`, so cancelling the caller does not cut it short.
    @discardableResult
    public func changeSetting(_ setting: RecorderSetting, to value: Int,
                              timings: SettingWriteTimings = .live,
                              progress: (@Sendable (SettingChangeStep) -> Void)? = nil) async throws -> Bool {
        guard setting.allowedValues.contains(value) else { throw SettingChangeError.invalidValue(setting, value) }
        let task = Task {
            try await self.writeGate.run {
                try await self.changeSettingFlow(setting, value, timings, progress)
            }
        }
        return try await task.value
    }

    /// Only the recovery (step 5 of `changeSetting`), for the "try to resume recording" button. When the
    /// recorder is already recording it sends no write at all.
    public func resumeRecording(timings: SettingWriteTimings = .live,
                                progress: (@Sendable (SettingChangeStep) -> Void)? = nil) async throws {
        let task = Task {
            try await self.writeGate.run {
                progress?(.resuming)
                guard await self.recoverRecording(timings) else { throw SettingChangeError.resumeFailed }
            }
        }
        try await task.value
    }

    /// Call after (re)connecting. True when a change was interrupted (app killed or backgrounded) and the
    /// recorder is not confirmed recording, so the app must show the warning and the resume button. Does
    /// nothing while a flow of this process is running (it owns the marker).
    public func interruptedWriteNeedsResume() async -> Bool {
        guard markerStore.isSet(), !(await writeGate.isBusy) else { return false }
        let state = await readRecordingState(timeout: SettingWriteTimings.live.recoveryReadTimeout)
        if state.mode == 1, state.flag == "1" {
            markerStore.set(false)
            return false
        }
        return true
    }

    /// Lets the app mirror whether a write flow is running (called with the current state at once).
    public func observeWriteActivity(_ handler: @escaping @Sendable (Bool) -> Void) async {
        await writeGate.setHandler(handler)
    }

    // MARK: flow

    private func changeSettingFlow(_ setting: RecorderSetting, _ value: Int, _ timings: SettingWriteTimings,
                                   _ progress: (@Sendable (SettingChangeStep) -> Void)?) async throws -> Bool {
        let mode = try await function(.workMode).intValue
        let current = try await settings()
        guard mode == 1, current["2016"] == "1" else {
            throw SettingChangeError.notRecording(workMode: mode, recordingFlag: current["2016"])
        }
        if current[setting.key] == String(value) { return false }

        // From here on the recorder may stop recording: remember it until recording is confirmed again.
        markerStore.set(true)
        var failure: Error?
        do {
            progress?(.stopping)
            try await send(.recording(false))
            guard await waitFor(timings.stopConfirm, timings.pollInterval, { $0["2016"] == "0" }).matched else {
                throw SettingChangeError.stopNotConfirmed
            }
            progress?(.writing)
            try await send(.setting(setting, value))
            let result = await waitFor(timings.applyConfirm, timings.pollInterval, { $0[setting.key] == String(value) })
            if !result.matched {
                throw SettingChangeError.notApplied(setting: setting, reported: result.last?[setting.key])
            }
        } catch {
            failure = error
        }

        progress?(.resuming)
        guard await recoverRecording(timings) else { throw SettingChangeError.resumeFailed }
        if let failure { throw failure }
        return true
    }

    /// Polls 3014 (after a first wait) until `matches`; a failed read keeps waiting.
    private func waitFor(_ timeout: Duration, _ interval: Duration,
                         _ matches: ([String: String]) -> Bool) async -> (matched: Bool, last: [String: String]?) {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var last: [String: String]?
        while true {
            try? await Task.sleep(for: interval)
            if let read = try? await settings() {
                last = read
                if matches(read) { return (true, read) }
            }
            if clock.now >= deadline { return (false, last) }
        }
    }

    /// Port of `ensure_recording` / `is_recording` in tools/rx5_field_test.py (same order, same waits).
    /// Each round: read 3037; only when it is not 1, send 3001 par=1 and wait; if the recorder is recording
    /// (3037 == 1, 3014 2016 == 1 and the 2016 counter rising) stop without writing; otherwise send 2001
    /// par=1, wait and check again. A failed or timed-out request is noted and the rounds go on.
    /// Clears the marker when recording is confirmed.
    func recoverRecording(_ timings: SettingWriteTimings) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timings.resumeBudget
        func remaining() -> Duration { deadline - clock.now }
        func writeTimeout() -> TimeInterval {
            max(3, min(timings.recoveryWriteTimeout, remaining().seconds))
        }
        func confirmed() -> Bool { markerStore.set(false); return true }

        while remaining() > .zero {
            let mode = try? await function(.workMode, timeout: timings.recoveryReadTimeout).intValue
            if mode != 1, remaining() > .zero {
                try? await send(.recordMode, timeout: writeTimeout())
                try? await Task.sleep(for: timings.settle)
            }
            if remaining() <= .zero { break }
            if await isRecording(timings) { return confirmed() }
            if remaining() <= .zero { break }
            try? await send(.recording(true), timeout: writeTimeout())
            try? await Task.sleep(for: timings.settle)
            if remaining() > .zero, await isRecording(timings) { return confirmed() }
        }
        return false
    }

    /// 3037 == 1, 3014 2016 == 1 and the 2016 seconds counter rising within up to three samples
    /// (a segment change resets it, so one more sample is allowed). Unreadable counts as "not recording".
    private func isRecording(_ timings: SettingWriteTimings) async -> Bool {
        let state = await readRecordingState(timeout: timings.recoveryReadTimeout)
        guard let mode = state.mode, let flag = state.flag else { return false }
        var samples = [await recordedSeconds(timeout: timings.recoveryReadTimeout)]
        for _ in 0..<2 {
            try? await Task.sleep(for: timings.settle)
            samples.append(await recordedSeconds(timeout: timings.recoveryReadTimeout))
            if Self.counterAdvancing(samples) { break }
        }
        return mode == 1 && flag == "1" && Self.counterAdvancing(samples)
    }

    private static func counterAdvancing(_ samples: [Int64?]) -> Bool {
        let known = samples.compactMap { $0 }
        return zip(known, known.dropFirst()).contains { $0 < $1 }
    }

    private func readRecordingState(timeout: TimeInterval) async -> (mode: Int64?, flag: String?) {
        guard let mode = try? await function(.workMode, timeout: timeout).intValue else { return (nil, nil) }
        guard let data = try? await fetch(.allSettings, timeout: timeout),
              let flags = try? SettingsXML.parse(data) else { return (mode, nil) }
        return (mode, flags["2016"])
    }

    private func recordedSeconds(timeout: TimeInterval) async -> Int64? {
        try? await function(.recordedSeconds, timeout: timeout).intValue
    }

    private func function(_ command: ReadCommand, timeout: TimeInterval) async throws -> FunctionResponse {
        let response = try FunctionResponse.parse(try await fetch(command, timeout: timeout))
        guard response.cmd == command.number else {
            throw RX5Error.parse("asked for \(command.rawValue), got \(response.cmd)")
        }
        guard response.status == 0 else { throw RX5Error.commandFailed(command: response.cmd, status: response.status) }
        return response
    }

    /// One approved write; the answer must echo the command and say Status 0. The only place the new
    /// write commands leave the kit, and the place where a setting value is checked once more.
    private func send(_ command: WriteCommand, timeout: TimeInterval? = nil) async throws {
        if case .setting(let setting, let value) = command, !setting.allowedValues.contains(value) {
            throw SettingChangeError.invalidValue(setting, value)
        }
        let response = try FunctionResponse.parse(try await fetch(endpoint.commandURL(command), timeout: timeout))
        guard response.cmd == command.number else {
            throw RX5Error.parse("asked for \(command.number), got \(response.cmd)")
        }
        guard response.status == 0 else { throw RX5Error.commandFailed(command: response.cmd, status: response.status) }
    }
}

private extension Duration {
    var seconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
