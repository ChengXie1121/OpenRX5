import XCTest
@testable import RX5Kit

/// The stop → write → read back → resume flow against a stateful fake recorder that behaves like the
/// field logs (W6, W7): settings are ignored while recording, 3001 par=1 leaves 3037 at 0, 2001 par=1
/// is what starts recording again.
final class SettingChangeTests: XCTestCase {
    private final class FakeRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _recording = true
        private var _mode = 1
        private var seconds = 100
        private(set) var values: [String: String] = [
            "2003": "1", "2011": "0", "2007": "1", "2008": "1", "2012": "0", "2006": "0", "3007": "0", "3028": "2",
        ]
        private var _stopSeen = false
        private var _markerAtStop: Bool?

        // Faults.
        var ignoreStop = false
        var readBackStuck = false
        var resumeIgnored = false
        var recordModeTimesOut = false
        var flagStuckRecording = false
        var secondsFrozen = false
        var onStop: (@Sendable () -> Void)?
        var markerProbe: (@Sendable () -> Bool)?

        var recording: Bool { get { locked { _recording } } set { locked { _recording = newValue } } }
        var mode: Int { get { locked { _mode } } set { locked { _mode = newValue } } }
        var stopSeen: Bool { locked { _stopSeen } }
        var markerAtStop: Bool? { locked { _markerAtStop } }

        private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

        func reply(to request: URLRequest) -> Reply {
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let cmd = items.first { $0.name == "cmd" }?.value ?? ""
            let par = items.first { $0.name == "par" }?.value
            var stopHook: (@Sendable () -> Void)?
            let result: Reply = locked {
                switch (cmd, par) {
                case ("3037", nil):
                    return xml("<Cmd>3037</Cmd><Status>0</Status><Value>\(_mode)</Value>")
                case ("2016", nil):
                    if _recording, !secondsFrozen { seconds += 1 }
                    return xml("<Cmd>2016</Cmd><Status>0</Status><Value>\(seconds)</Value>")
                case ("3014", nil):
                    var body = "<Cmd>2016</Cmd><Status>\(_recording || flagStuckRecording ? 1 : 0)</Status>"
                    for key in values.keys.sorted() { body += "<Cmd>\(key)</Cmd><Status>\(values[key]!)</Status>" }
                    return xml(body)
                case ("2001", "0"):
                    _stopSeen = true
                    _markerAtStop = markerProbe?()
                    stopHook = onStop
                    if !ignoreStop { _recording = false; _mode = 0 }
                    return xml("<Cmd>2001</Cmd><Status>0</Status>")
                case ("2001", "1"):
                    if !resumeIgnored { _recording = true; _mode = 1 }
                    return xml("<Cmd>2001</Cmd><Status>0</Status>")
                case ("3001", "1"):
                    if recordModeTimesOut { return .failure(URLError(.timedOut)) }
                    return xml("<Cmd>3001</Cmd><Status>0</Status>") // 3037 stays 0, as in the field
                case ("3028", _?):
                    values["3028"] = par
                    return xml("<Cmd>3028</Cmd><Status>0</Status>")
                case (_, let par?) where values[cmd] != nil:
                    if !_recording, !readBackStuck { values[cmd] = par } // ignored while recording
                    return xml("<Cmd>\(cmd)</Cmd><Status>0</Status>")
                default:
                    return .response(status: 404)
                }
            }
            stopHook?()
            return result
        }

        private func xml(_ body: String) -> Reply {
            .response(status: 200, headers: ["Content-Type": "text/xml"], body: Data("<Function>\(body)</Function>".utf8))
        }
    }

    private var fake: FakeRecorder!
    private var store: InMemoryWriteMarkerStore!
    private var client: RX5Client!

    private var fast: SettingWriteTimings {
        var t = SettingWriteTimings()
        t.stopConfirm = .milliseconds(200)
        t.pollInterval = .milliseconds(5)
        t.applyConfirm = .milliseconds(100)
        t.resumeBudget = .milliseconds(500)
        t.settle = .milliseconds(5)
        return t
    }

    override func setUp() { resetFake() }

    private func resetFake() {
        fake = FakeRecorder()
        store = InMemoryWriteMarkerStore()
        let fake = fake!, store = store!
        fake.markerProbe = { store.isSet() }
        StubURLProtocol.install { fake.reply(to: $0) }
        client = RX5Client(configuration: StubURLProtocol.configuration(), markerStore: store)
    }

    /// `3037`, `2001:0`, `2003:2`: command, plus `:par` when the request has one.
    private var sequence: [String] {
        StubURLProtocol.requests.map { request in
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let cmd = items.first { $0.name == "cmd" }?.value ?? "?"
            return items.first { $0.name == "par" }.map { "\(cmd):\($0.value ?? "")" } ?? cmd
        }
    }

    private var writes: [String] { sequence.filter { $0.contains(":") } }

    // MARK: URLs and values

    func testEveryWriteURLIsExact() {
        let endpoint = RX5Endpoint()
        let expected: [(RecorderSetting, Int, String)] = [
            (.loopLength, 2, "2003"), (.gSensor, 1, "2011"), (.audio, 0, "2007"), (.dateStamp, 1, "2008"),
            (.bootRecord, 0, "2012"), (.motionDetect, 1, "2006"), (.autoPowerOff, 3, "3007"),
        ]
        for (setting, value, cmd) in expected {
            XCTAssertEqual(endpoint.commandURL(WriteCommand.setting(setting, value)).absoluteString,
                           "http://192.168.1.254/?custom=1&cmd=\(cmd)&par=\(value)")
        }
        XCTAssertEqual(endpoint.commandURL(WriteCommand.recording(false)).absoluteString, "http://192.168.1.254/?custom=1&cmd=2001&par=0")
        XCTAssertEqual(endpoint.commandURL(WriteCommand.recording(true)).absoluteString, "http://192.168.1.254/?custom=1&cmd=2001&par=1")
        XCTAssertEqual(endpoint.commandURL(WriteCommand.recordMode).absoluteString, "http://192.168.1.254/?custom=1&cmd=3001&par=1")
    }

    func testAllowedValuesAreExactlyTheApprovedOnes() {
        XCTAssertEqual(RecorderSetting.allCases.map(\.rawValue), [2003, 2011, 2007, 2008, 2012, 2006, 3007])
        XCTAssertEqual(RecorderSetting.loopLength.allowedValues, [1, 2, 3], "0 would turn loop recording off")
        XCTAssertEqual(RecorderSetting.gSensor.allowedValues, [0, 1, 2, 3])
        for s in [RecorderSetting.audio, .dateStamp, .bootRecord, .motionDetect] { XCTAssertEqual(s.allowedValues, [0, 1]) }
        XCTAssertEqual(RecorderSetting.autoPowerOff.allowedValues, [0, 1, 2, 3])
    }

    func testValueOutsideAllowedValuesSendsNothing() async {
        let bad: [(RecorderSetting, Int)] = [(.loopLength, 0), (.loopLength, 4), (.gSensor, 4), (.audio, 2),
                                             (.dateStamp, -1), (.bootRecord, 2), (.motionDetect, 3), (.autoPowerOff, 4)]
        for (setting, value) in bad {
            do {
                _ = try await client.changeSetting(setting, to: value, timings: fast)
                XCTFail("expected invalidValue for \(setting) \(value)")
            } catch let error as SettingChangeError {
                XCTAssertEqual(error, .invalidValue(setting, value))
            } catch { XCTFail("\(error)") }
        }
        XCTAssertEqual(sequence, [])
        XCTAssertFalse(store.isSet())
    }

    // MARK: happy path

    func testHappyPathSendsTheExactRequestSequence() async throws {
        let steps = StepRecorder()
        let wrote = try await client.changeSetting(.loopLength, to: 2, timings: fast, progress: { steps.add($0) })
        XCTAssertTrue(wrote)
        XCTAssertEqual(sequence, Self.happySequence)
        XCTAssertEqual(fake.values["2003"], "2")
        XCTAssertTrue(fake.recording)
        XCTAssertEqual(fake.mode, 1)
        XCTAssertFalse(store.isSet(), "marker cleared once recording is confirmed")
        XCTAssertEqual(steps.steps, [.stopping, .writing, .resuming])
    }

    private static let happySequence = [
            "3037", "3014",                       // gate: recording mode and flag, and current value
            "2001:0", "3014",                     // stop, confirmed by the 2016 flag
            "2003:2", "3014",                     // write, read back
            "3037", "3001:1",                     // recovery: mode is 0, so 3001
            "3037", "3014", "2016", "2016", "2016", // not recording: counter flat over three samples
            "2001:1",                             // resume
            "3037", "3014", "2016", "2016",       // recording check: counter rising
        ]

    func testEverySettingIsWrittenBetweenStopAndResume() async throws {
        for setting in RecorderSetting.allCases {
            resetFake()
            let current = Int(fake.values[setting.key]!)!
            let target = setting.allowedValues.first { $0 != current }!
            let wrote = try await client.changeSetting(setting, to: target, timings: fast)
            XCTAssertTrue(wrote)
            XCTAssertEqual(writes, ["2001:0", "\(setting.key):\(target)", "3001:1", "2001:1"], "\(setting)")
            XCTAssertEqual(fake.values[setting.key], String(target))
            XCTAssertTrue(fake.recording)
        }
    }

    func testAlreadyTheTargetValueSendsOnlyTheTwoReads() async throws {
        let wrote = try await client.changeSetting(.loopLength, to: 1, timings: fast)
        XCTAssertFalse(wrote)
        XCTAssertEqual(sequence, ["3037", "3014"])
        XCTAssertFalse(store.isSet())
    }

    func testMarkerIsSetBeforeTheStopRequest() async throws {
        _ = try await client.changeSetting(.audio, to: 0, timings: fast)
        XCTAssertEqual(fake.markerAtStop, true)
    }

    // MARK: gates

    func testNotRecordingBecauseOfWorkModeWritesNothing() async {
        fake.mode = 3
        fake.recording = false
        await assertThrows(.notRecording(workMode: 3, recordingFlag: "0"))
        XCTAssertEqual(writes, [])
        XCTAssertFalse(store.isSet())
    }

    func testNotRecordingBecauseOfFlagWritesNothing() async {
        fake.recording = false // 3037 still 1 (the user stopped recording by hand)
        await assertThrows(.notRecording(workMode: 1, recordingFlag: "0"))
        XCTAssertEqual(writes, [])
    }

    // MARK: failures always end with recording checked

    func testStopNotConfirmedWritesNoSettingAndSendsNoResumeWhileStillRecording() async {
        fake.ignoreStop = true
        await assertThrows(.stopNotConfirmed)
        XCTAssertEqual(writes, ["2001:0"], "no setting write, and no 3001 / 2001 par=1 while it is still recording")
        XCTAssertEqual(Array(sequence.suffix(5)), ["3037", "3037", "3014", "2016", "2016"], "recovery only checks")
        XCTAssertEqual(fake.values["2003"], "1")
        XCTAssertFalse(store.isSet(), "recording was confirmed")
    }

    func testStopNotConfirmedButRecorderReallyStoppedGetsResumed() async {
        fake.flagStuckRecording = true // 2001 par=0 worked, but 3014 keeps saying 2016 = 1
        await assertThrows(.stopNotConfirmed)
        XCTAssertEqual(writes, ["2001:0", "3001:1", "2001:1"], "no setting write; recovery brings recording back")
        XCTAssertTrue(fake.recording)
        XCTAssertEqual(fake.values["2003"], "1")
    }

    func testReadBackThatNeverChangesResumesAndThrowsNotApplied() async {
        fake.readBackStuck = true
        await assertThrows(.notApplied(setting: .loopLength, reported: "1"), to: 2)
        XCTAssertEqual(writes, ["2001:0", "2003:2", "3001:1", "2001:1"])
        XCTAssertTrue(fake.recording)
        XCTAssertFalse(store.isSet())
    }

    func testResumeThatNeverWorksSendsResumeAgainAndThrowsResumeFailed() async {
        fake.resumeIgnored = true
        await assertThrows(.resumeFailed)
        assertRecoveryRounds(Array(writes.dropFirst(2)), minRounds: 2)
        XCTAssertFalse(fake.recording)
        XCTAssertTrue(store.isSet(), "marker stays so the next connection warns")
    }

    func testResumeFailedBeatsNotApplied() async {
        fake.readBackStuck = true
        fake.resumeIgnored = true
        await assertThrows(.resumeFailed, to: 2)
        XCTAssertEqual(Array(writes.prefix(4)), ["2001:0", "2003:2", "3001:1", "2001:1"])
        assertRecoveryRounds(Array(writes.dropFirst(2)), minRounds: 2)
        XCTAssertTrue(store.isSet())
    }

    func testFrozenSecondsCounterIsNotRecording() async {
        fake.secondsFrozen = true // 3037 = 1 and flag = 1 after 2001 par=1, but the counter never moves
        await assertThrows(.resumeFailed)
        XCTAssertEqual(Array(writes.prefix(4)), ["2001:0", "2003:2", "3001:1", "2001:1"])
        XCTAssertGreaterThanOrEqual(writes.count, 5, "keeps sending 2001 par=1")
        XCTAssertTrue(writes.dropFirst(3).allSatisfy { $0 == "2001:1" }, "3037 is 1 now, so no more 3001: \(writes)")
        XCTAssertTrue(store.isSet())
    }

    func testLiveTimingsAreTheFieldValues() {
        let t = SettingWriteTimings.live
        XCTAssertEqual(t.resumeBudget, .seconds(60))
        XCTAssertEqual(t.stopConfirm, .seconds(10))
        XCTAssertEqual(t.applyConfirm, .seconds(5))
        XCTAssertEqual(t.settle, .seconds(3))
        XCTAssertEqual(t.recoveryWriteTimeout, 20)
        XCTAssertEqual(t.recoveryReadTimeout, 5)
    }

    func testRecordModeTimeoutStillSendsStartRecording() async throws {
        fake.recordModeTimesOut = true
        let wrote = try await client.changeSetting(.audio, to: 0, timings: fast)
        XCTAssertTrue(wrote)
        XCTAssertTrue(writes.contains("3001:1"))
        XCTAssertTrue(writes.contains("2001:1"), "a timed-out 3001 must not stop the recovery")
        XCTAssertTrue(fake.recording)
    }

    func testModeAlreadyOneButNotRecordingSendsOnlyStartRecording() async throws {
        fake.mode = 1
        fake.recording = false
        try await client.resumeRecording(timings: fast)
        XCTAssertEqual(writes, ["2001:1"], "3037 is 1, so no 3001")
        XCTAssertTrue(fake.recording)
    }

    func testResumeWhenAlreadyRecordingSendsNoWrite() async throws {
        store.set(true)
        try await client.resumeRecording(timings: fast)
        XCTAssertEqual(writes, [])
        XCTAssertEqual(sequence, ["3037", "3037", "3014", "2016", "2016"])
        XCTAssertFalse(store.isSet())
    }

    func testResumeRecordingThrowsResumeFailed() async {
        fake.mode = 0
        fake.recording = false
        fake.resumeIgnored = true
        do {
            try await client.resumeRecording(timings: fast)
            XCTFail("expected resumeFailed")
        } catch let error as SettingChangeError {
            XCTAssertEqual(error, .resumeFailed)
        } catch { XCTFail("\(error)") }
    }

    // MARK: cancellation and exclusion

    func testCancellingTheCallerStillRunsTheRecovery() async {
        let box = TaskBox()
        fake.onStop = { box.cancel() }
        let task = Task { try await client.changeSetting(.loopLength, to: 2, timings: fast) }
        box.task = task
        _ = try? await task.value
        XCTAssertEqual(writes, ["2001:0", "2003:2", "3001:1", "2001:1"])
        XCTAssertTrue(fake.recording, "recording is back although the caller was cancelled at the stop")
        XCTAssertEqual(fake.values["2003"], "2")
        XCTAssertFalse(store.isSet())
    }

    func testOtherWritesAreBusyWhileAChangeRunsAndAfterCallerCancel() async throws {
        var timings = fast
        timings.settle = .milliseconds(40)
        let box = TaskBox()
        fake.onStop = { box.cancel() }
        let task = Task { try await client.changeSetting(.loopLength, to: 2, timings: timings) }
        box.task = task
        for _ in 0..<2000 where !fake.stopSeen { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(fake.stopSeen)

        await assertBusy { _ = try await self.client.switchLiveLayout(to: .rearOnly) }
        await assertBusy { try await self.client.resumeRecording(timings: timings) }
        await assertBusy { _ = try await self.client.changeSetting(.audio, to: 0, timings: timings) }
        XCTAssertFalse(fake.recording, "the first flow is still in its recovery: the gate is held although the caller is cancelled")

        _ = try? await task.value
        XCTAssertTrue(fake.recording)
        XCTAssertEqual(writes, ["2001:0", "2003:2", "3001:1", "2001:1"], "the busy calls sent nothing")
        XCTAssertFalse(sequence.contains("3028"))
        // The gate is free again once the flow has ended.
        _ = try await client.switchLiveLayout(to: .rearOnly, pollInterval: .milliseconds(5), confirmTimeout: .milliseconds(100))
        XCTAssertEqual(fake.values["3028"], "1")
    }

    func testGateObserverSeesTheFlowStartAndEnd() async throws {
        let seen = StepRecorder()
        await client.observeWriteActivity { seen.addBusy($0) }
        _ = try await client.changeSetting(.audio, to: 0, timings: fast)
        XCTAssertEqual(seen.busyStates, [false, true, false])
    }

    // MARK: interrupted flow (app killed)

    func testConnectionCheckWithoutMarkerSendsNothing() async {
        let needs = await client.interruptedWriteNeedsResume()
        XCTAssertFalse(needs)
        XCTAssertEqual(sequence, [])
    }

    func testConnectionCheckWithMarkerAndNotRecordingNeedsResume() async {
        store.set(true)
        fake.recording = false
        fake.mode = 0
        let needs = await client.interruptedWriteNeedsResume()
        XCTAssertTrue(needs)
        XCTAssertTrue(store.isSet(), "marker stays until recording is confirmed")
        XCTAssertEqual(writes, [], "the check only reads")
    }

    func testConnectionCheckWithMarkerAndRecordingClearsIt() async {
        store.set(true)
        let needs = await client.interruptedWriteNeedsResume()
        XCTAssertFalse(needs)
        XCTAssertFalse(store.isSet())
    }

    func testConnectionCheckWithMarkerAndFlagZeroButModeOneNeedsResume() async {
        store.set(true)
        fake.mode = 1
        fake.recording = false // 3037 = 1, 2016 flag = 0
        let needs = await client.interruptedWriteNeedsResume()
        XCTAssertTrue(needs)
        XCTAssertTrue(store.isSet(), "marker stays")
    }

    func testConnectionCheckWhileFlowRunsSendsNothingThenReportsAfterItFailed() async throws {
        var timings = fast
        timings.settle = .milliseconds(40)
        fake.resumeIgnored = true
        let task = Task { try await client.changeSetting(.loopLength, to: 2, timings: timings) }
        for _ in 0..<2000 where !fake.stopSeen { try await Task.sleep(for: .milliseconds(1)) }
        let before = sequence.count
        let during = await client.interruptedWriteNeedsResume()
        XCTAssertFalse(during, "the running flow owns the marker")
        XCTAssertEqual(sequence.count, before, "no extra request while the gate is held")
        XCTAssertTrue(store.isSet())
        _ = try? await task.value
        let after = await client.interruptedWriteNeedsResume()
        XCTAssertTrue(after, "flow ended with resumeFailed and the recorder is not recording")
        XCTAssertTrue(store.isSet())
    }

    func testConnectionCheckWhileFlowRunsDoesNotDisturbTheSequence() async throws {
        var timings = fast
        timings.settle = .milliseconds(40)
        let task = Task { try await client.changeSetting(.loopLength, to: 2, timings: timings) }
        for _ in 0..<2000 where !fake.stopSeen { try await Task.sleep(for: .milliseconds(1)) }
        let during = await client.interruptedWriteNeedsResume()
        XCTAssertFalse(during)
        _ = try await task.value
        XCTAssertEqual(sequence, Self.happySequence, "the probe added no request")
        XCTAssertFalse(store.isSet())
    }

    // MARK: helpers

    /// `writes` after the setting write: every round is 3001 par=1 then 2001 par=1 (3037 stays 0 while the
    /// recorder ignores 2001 par=1).
    private func assertRecoveryRounds(_ all: [String], minRounds: Int, line: UInt = #line) {
        // The budget may run out between the 3001 and the 2001 of the last round.
        var rest = all
        if rest.count % 2 == 1 { XCTAssertEqual(rest.removeLast(), "3001:1", line: line) }
        XCTAssertGreaterThanOrEqual(rest.count / 2, minRounds, line: line)
        for pair in stride(from: 0, to: rest.count - 1, by: 2) {
            XCTAssertEqual(Array(rest[pair...pair + 1]), ["3001:1", "2001:1"], line: line)
        }
    }

    private func assertThrows(_ expected: SettingChangeError, to value: Int = 2, line: UInt = #line) async {
        do {
            _ = try await client.changeSetting(.loopLength, to: value, timings: fast)
            XCTFail("expected \(expected)", line: line)
        } catch let error as SettingChangeError {
            XCTAssertEqual(error, expected, line: line)
        } catch { XCTFail("\(error)", line: line) }
    }

    private func assertBusy(_ body: () async throws -> Void, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected busy", line: line)
        } catch let error as SettingChangeError {
            XCTAssertEqual(error, .busy, line: line)
        } catch { XCTFail("\(error)", line: line) }
    }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _task: Task<Bool, Error>?
    var task: Task<Bool, Error>? {
        get { lock.lock(); defer { lock.unlock() }; return _task }
        set { lock.lock(); _task = newValue; lock.unlock() }
    }
    func cancel() { task?.cancel() }
}

private final class StepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _steps: [SettingChangeStep] = []
    private var _busy: [Bool] = []
    var steps: [SettingChangeStep] { lock.lock(); defer { lock.unlock() }; return _steps }
    var busyStates: [Bool] { lock.lock(); defer { lock.unlock() }; return _busy }
    func add(_ step: SettingChangeStep) { lock.lock(); _steps.append(step); lock.unlock() }
    func addBusy(_ value: Bool) { lock.lock(); _busy.append(value); lock.unlock() }
}
