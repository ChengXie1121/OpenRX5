import Foundation

public struct ConnectionInfo: Equatable, Sendable {
    /// Full 8005 string, e.g. `*LZXA221_935H_V1.05-WZX_456#_MODIFY*May 28 2021, 14:47:57`.
    public let fingerprint: String
}

/// Command client. Reads are members of `ReadCommand`, never with parameters; writes are the closed
/// `WriteCommand` set (Cheng approved 3028 on 2026-11-17; 2001, 3001 par=1 and seven recording settings on
/// 2026-11-25), sent only through `switchLiveLayout`, `changeSetting` and `resumeRecording`.
public final class RX5Client: Sendable {
    public static let commandTimeout: TimeInterval = 8

    public let endpoint: RX5Endpoint
    private let session: URLSession
    private let timeZone: TimeZone
    let writeGate = RecorderWriteGate()
    let markerStore: WriteMarkerStore

    /// - Parameters:
    ///   - configuration: injectable for tests (`protocolClasses`); timeouts and caching are overridden.
    ///   - timeZone: zone in which the recorder's clock (file names, `TIME`) is read.
    ///   - markerStore: where the "a stop/write/resume is in progress" marker survives the app being killed.
    public init(endpoint: RX5Endpoint = RX5Endpoint(), configuration: URLSessionConfiguration = .ephemeral,
                timeZone: TimeZone = .current, markerStore: WriteMarkerStore = InMemoryWriteMarkerStore()) {
        self.endpoint = endpoint
        self.markerStore = markerStore
        self.timeZone = timeZone
        self.session = makeSession(configuration, requestTimeout: Self.commandTimeout)
    }

    /// Checks 3016 and then the 8005 fingerprint. Nothing else is sent when the fingerprint does not match.
    /// An answer that is not RX5-shaped XML counts as "not an RX5".
    public func connect() async throws -> ConnectionInfo {
        do {
            _ = try await function(.heartbeat)
            let response = try await function(.firmwareFingerprint)
            guard let fingerprint = response.string, RX5Fingerprint.matches(fingerprint) else {
                throw RX5Error.notRX5(response.string ?? "no fingerprint")
            }
            return ConnectionInfo(fingerprint: fingerprint)
        } catch RX5Error.parse(let reason) {
            throw RX5Error.notRX5(reason)
        }
    }

    public func heartbeat() async throws {
        _ = try await function(.heartbeat)
    }

    /// Single-value commands (everything except 3014 and 3015). `Status != 0` throws.
    public func function(_ command: ReadCommand) async throws -> FunctionResponse {
        let data = try await fetch(command)
        let response = try FunctionResponse.parse(data)
        guard response.cmd == command.number else {
            throw RX5Error.parse("asked for \(command.rawValue), got \(response.cmd)")
        }
        guard response.status == 0 else {
            throw RX5Error.commandFailed(command: response.cmd, status: response.status)
        }
        return response
    }

    /// 3014: current value of every setting, keyed by command number (e.g. `["2003": "1"]`).
    public func settings() async throws -> [String: String] {
        try SettingsXML.parse(try await fetch(.allSettings))
    }

    /// 3015: every recording on the card, including the one being written right now.
    public func listRecordings() async throws -> [RecordingFile] {
        try RecordingFile.parseList(try await fetch(.fileList), timeZone: timeZone)
    }

    /// Switches the live picture (3028) and waits until 3014 reports it.
    ///
    /// Only in recording mode (3037 == 1), the only mode 3028 was tested in. Skips the write when 3014
    /// already reports the layout. The field test read 3014 two seconds after writing, so how fast
    /// 3014 follows is not known: it is polled every `pollInterval` until `confirmTimeout`.
    /// - Returns: false when nothing was written because the layout was already set.
    @discardableResult
    public func switchLiveLayout(to layout: LiveLayout, pollInterval: Duration = .milliseconds(500),
                                 confirmTimeout: Duration = .seconds(3)) async throws -> Bool {
        try await writeGate.run {
            try await self.switchLiveLayoutUngated(to: layout, pollInterval: pollInterval, confirmTimeout: confirmTimeout)
        }
    }

    private func switchLiveLayoutUngated(to layout: LiveLayout, pollInterval: Duration,
                                         confirmTimeout: Duration) async throws -> Bool {
        let mode = try await function(.workMode).intValue
        guard mode == 1 else { throw LayoutSwitchError.notInRecordingMode(workMode: mode) }
        let wanted = String(layout.rawValue)
        if try await settings()["3028"] == wanted { return false }

        let command = WriteCommand.liveLayout(layout)
        let response = try FunctionResponse.parse(try await fetch(endpoint.commandURL(command)))
        guard response.cmd == command.number else {
            throw RX5Error.parse("asked for \(command.number), got \(response.cmd)")
        }
        guard response.status == 0 else {
            throw RX5Error.commandFailed(command: response.cmd, status: response.status)
        }

        let clock = ContinuousClock()
        let deadline = clock.now + confirmTimeout
        var reported: String?
        while true {
            try await Task.sleep(for: pollInterval)
            do {
                reported = try await settings()["3028"]
                if reported == wanted { return true }
            } catch is RX5Error {
                // The write already went out; one failed read must not end the wait early.
            }
            if clock.now >= deadline { throw LayoutSwitchError.notApplied(requested: layout, reported: reported) }
        }
    }

    private func fetch(_ command: ReadCommand) async throws -> Data {
        try await fetch(endpoint.commandURL(command))
    }

    func fetch(_ command: ReadCommand, timeout: TimeInterval) async throws -> Data {
        try await fetch(endpoint.commandURL(command), timeout: timeout)
    }

    func fetch(_ url: URL, timeout: TimeInterval? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let timeout { request.timeoutInterval = timeout }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else { throw RX5Error.parse("not an HTTP response") }
        guard (200..<300).contains(http.statusCode) else { throw RX5Error.http(statusCode: http.statusCode) }
        return data
    }
}
