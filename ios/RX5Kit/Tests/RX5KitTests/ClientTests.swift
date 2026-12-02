import AVFoundation
import XCTest
@testable import RX5Kit

final class ClientTests: XCTestCase {
    private let taipei = TimeZone(identifier: "Asia/Taipei")!
    private let frontName = "2026_1116_080736_020A.TS"
    private let path020A = "/Novatek/Movie/2026_1116_080736_020A.TS"
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = try makeTempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    private func client() -> RX5Client {
        RX5Client(configuration: StubURLProtocol.configuration(), timeZone: taipei)
    }

    private func queue() -> FileTransferQueue {
        FileTransferQueue(configuration: StubURLProtocol.configuration())
    }

    /// A 3015 answer in which the file under test has a small, test-sized SIZE.
    private func listXML(size020A: Int) throws -> Data {
        let xml = try String(contentsOf: Fixture.url("cmd_3015_22files.xml"))
            .replacingOccurrences(of: "<SIZE>96504160</SIZE>", with: "<SIZE>\(size020A)</SIZE>")
        return Data(xml.utf8)
    }

    private func file(size: Int, name: String = "2026_1116_080736_020A.TS") -> RecordingFile {
        let xml = """
        <LIST><ALLFile><File><NAME>\(name)</NAME><FPATH>A:\\Novatek\\Movie\\\(name)</FPATH><SIZE>\(size)</SIZE>\
        <TIMECODE>1</TIMECODE><TIME>2026/11/16 08:08:34</TIME><ATTR>32</ATTR></File></ALLFile></LIST>
        """
        return try! RecordingFile.parseList(Data(xml.utf8), timeZone: taipei)[0]
    }

    private func blob(_ size: Int, seed: UInt8 = 1) -> Data {
        Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
    }

    private func assertNoFiles(in dir: URL, file: StaticString = #filePath, line: UInt = #line) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertEqual(names, [], "no output and no leftover partial file expected", file: file, line: line)
    }

    // MARK: connect and commands

    func testConnectChecksHeartbeatAndFingerprintOnly() async throws {
        try FakeRX5.withRealFixtures().install()
        let info = try await client().connect()
        XCTAssertEqual(info.fingerprint, "*LZXA221_935H_V1.05-WZX_456#_MODIFY*May 28 2021, 14:47:57")
        XCTAssertEqual(StubURLProtocol.requests.map(\.url.absoluteString), [
            "http://192.168.1.254/?custom=1&cmd=3016",
            "http://192.168.1.254/?custom=1&cmd=8005",
        ])
    }

    func testConnectToAnotherDeviceFailsAsNotRX5() async throws {
        var fake = try FakeRX5.withRealFixtures()
        fake.commandXML["8005"] = Data("""
        <?xml version="1.0" encoding="UTF-8" ?><Function><Cmd>8005</Cmd><Status>0</Status><String>*OTHER_CAMERA*</String></Function>
        """.utf8)
        fake.install()
        do {
            _ = try await client().connect()
            XCTFail("expected notRX5")
        } catch {
            XCTAssertEqual(error as? RX5Error, .notRX5("*OTHER_CAMERA*"))
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 2, "nothing else is sent to a device that is not an RX5")
    }

    func testConnectToAWebServerThatAnswersHTMLFailsAsNotRX5() async throws {
        StubURLProtocol.install { _ in .response(status: 200, body: Data("<html><body>router</body></html>".utf8)) }
        do {
            _ = try await client().connect()
            XCTFail("expected notRX5")
        } catch {
            XCTAssertEqual(error as? RX5Error, .notRX5("unexpected root element <html>"))
        }
    }

    func testErrorsAreDistinguished() async throws {
        let cases: [(Reply, RX5Error)] = [
            (.failure(URLError(.timedOut)), .timeout),
            (.failure(URLError(.cannotConnectToHost)), .transport(.cannotConnectToHost)),
            (.failure(URLError(.notConnectedToInternet)), .transport(.notConnectedToInternet)),
            (.response(status: 500), .http(statusCode: 500)),
            (.response(status: 200, body: Data("<Function><Cmd>3012</Cmd><Status>-5</Status></Function>".utf8)),
             .commandFailed(command: 3012, status: -5)),
            (.response(status: 200, body: Data("<Function><Cmd>3016</Cmd><Status>0</Status></Function>".utf8)),
             .parse("asked for 3012, got 3016")),
            (.response(status: 200, body: Data("garbage".utf8)), .parse("invalid XML: The operation couldn’t be completed. (NSXMLParserErrorDomain error 4.)")),
        ]
        for (reply, expected) in cases {
            StubURLProtocol.install { _ in reply }
            do {
                _ = try await client().function(.firmwareVersion)
                XCTFail("expected \(expected)")
            } catch let error as RX5Error {
                if case .parse = expected, case .parse = error { continue } // message text comes from Foundation
                XCTAssertEqual(error, expected)
            }
        }
    }

    func testSettingsAndFileListThroughTheClient() async throws {
        try FakeRX5.withRealFixtures().install()
        let c = client()
        let settings = try await c.settings()
        XCTAssertEqual(settings.count, 22)
        XCTAssertEqual(settings["3028"], "2")
        let files = try await c.listRecordings()
        XCTAssertEqual(files.count, 22)
        XCTAssertEqual(files[20].name, "2026_1116_080856_021B.TS")
        let free = try await c.function(.freeSpaceBytes)
        XCTAssertEqual(free.intValue, 27_362_131_968)
    }

    // MARK: read-only guarantee

    func testFullFlowSendsOnlyWhitelistedReadRequests() async throws {
        let head = try Fixture.data("020A_head_2MB.ts")
        try FakeRX5.withRealFixtures(files: [path020A: head], listXML: listXML(size020A: head.count)).install()
        let c = client()
        let q = queue()

        _ = try await c.connect()
        let files = try await c.listRecordings()
        let groups = RecordingGroup.group(files)
        let front = try XCTUnwrap(groups[9].front)
        XCTAssertEqual(front.name, frontName)
        XCTAssertEqual(front.size, Int64(head.count))
        XCTAssertTrue(groups[9].isDownloadable)

        let thumbnailHead = try await q.fetchHead(of: front)
        XCTAssertEqual(thumbnailHead, head.prefix(256 * 1024))
        let image = try TSThumbnailer.thumbnail(fromHead: thumbnailHead)
        XCTAssertEqual(image.width, 1920)
        XCTAssertEqual(image.height, 1080)
        assertMatchesFrame0Luminance(image)

        let ts = tmp.appendingPathComponent("front.ts")
        let progress = ProgressRecorder()
        try await q.download(front, to: ts) { received, total in
            XCTAssertEqual(total, Int64(head.count))
            progress.record(Double(received))
        }
        XCTAssertEqual(try Data(contentsOf: ts), head)
        XCTAssertEqual(progress.values.last, Double(head.count))

        let mp4 = tmp.appendingPathComponent("front.mp4")
        try await MP4Remuxer.remux(tsURL: ts, to: mp4)
        let tracks = try await AVURLAsset(url: mp4).load(.tracks)
        XCTAssertEqual(tracks.count, 2)

        let heartbeat = Heartbeat(client: c, interval: .milliseconds(10))
        heartbeat.start()
        var iterator = heartbeat.states.makeAsyncIterator()
        let first = await iterator.next()
        heartbeat.stop()
        XCTAssertEqual(first, .connected)

        let requests = StubURLProtocol.requests
        XCTAssertGreaterThanOrEqual(requests.count, 7)
        let allowedCommands = Set(ReadCommand.allCases.map(\.rawValue))
        var commandsSeen = Set<String>()
        for request in requests {
            let text = request.url.absoluteString
            for forbidden in ["par=", "str=", "del", "?del"] {
                XCTAssertFalse(text.contains(forbidden), "\(forbidden) in \(text)")
            }
            XCTAssertEqual(request.url.host, "192.168.1.254")
            XCTAssertTrue(["GET", "HEAD"].contains(request.method), request.method)
            if request.url.path == "/" {
                let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!
                XCTAssertEqual(items.map(\.name), ["custom", "cmd"], text)
                XCTAssertEqual(items[0].value, "1")
                let cmd = items[1].value!
                XCTAssertTrue(allowedCommands.contains(cmd), "cmd \(cmd) is not whitelisted")
                commandsSeen.insert(cmd)
            } else {
                XCTAssertEqual(request.url.path, path020A, "only the listed recording may be requested")
                XCTAssertEqual(request.query, "")
            }
        }
        XCTAssertEqual(commandsSeen, ["3016", "8005", "3015"])
        XCTAssertEqual(requests.filter { $0.url.path == path020A }.map(\.method), ["GET", "HEAD", "GET"],
                       "thumbnail range GET, then HEAD + GET for the download")
        XCTAssertEqual(requests.first { $0.url.path == path020A }?.range, "bytes=0-262143")
    }

    // MARK: serial file server access

    func testThumbnailsAndDownloadsNeverOverlap() async throws {
        let a = blob(300_000, seed: 1), b = blob(200_000, seed: 2)
        let pathB = "/Novatek/Movie/2026_1116_080736_019B.TS"
        try FakeRX5.withRealFixtures(files: [path020A: a, pathB: b]).install()
        let q = queue()
        let fileA = file(size: a.count), fileB = file(size: b.count, name: "2026_1116_080736_019B.TS")
        let outA = tmp.appendingPathComponent("a.ts"), outB = tmp.appendingPathComponent("b.ts")

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await q.download(fileA, to: outA) }
            group.addTask { try await q.download(fileB, to: outB) }
            group.addTask { _ = try await q.fetchHead(of: fileA, byteCount: 4096) }
            group.addTask { _ = try await q.fetchHead(of: fileB, byteCount: 4096) }
            try await group.waitForAll()
        }
        XCTAssertEqual(StubURLProtocol.maxInFlightFileRequests, 1)
        XCTAssertEqual(try Data(contentsOf: outA), a)
        XCTAssertEqual(try Data(contentsOf: outB), b)
    }

    // MARK: download

    func testSuccessfulDownloadWritesExactlySizeBytes() async throws {
        let data = blob(100_000)
        try FakeRX5.withRealFixtures(files: [path020A: data]).install()
        let out = tmp.appendingPathComponent("x.ts")
        try await queue().download(file(size: data.count), to: out)
        XCTAssertEqual(try Data(contentsOf: out), data)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int, 100_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + ".part"))
    }

    func testDownloadFailsWhen200ReturnsOnly128Bytes() async throws {
        let size = 100_000
        StubURLProtocol.install { request in
            if request.httpMethod == "HEAD" { return .response(status: 200, headers: ["Content-Length": "\(size)"]) }
            // What the recorder does to the second of two simultaneous downloads.
            return .response(status: 200, headers: ["Content-Length": "\(size)"], body: Data(repeating: 7, count: 128))
        }
        let out = tmp.appendingPathComponent("x.ts")
        do {
            try await queue().download(file(size: size), to: out)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? TransferError, .shortBody(expected: 100_000, received: 128))
        }
        assertNoFiles(in: tmp)
    }

    func testDownloadFailsWhenContentRangeTotalChangesOnResume() async throws {
        let data = blob(100_000)
        let fake = try FakeRX5.withRealFixtures(files: [path020A: data])
        var calls = 0
        // First call: connection drops after 40 000 bytes. Resume: server now claims a different total, also after the restart.
        StubURLProtocol.install { request in
            guard request.httpMethod != "HEAD", request.url?.path == self.path020A else { return fake.reply(to: request) }
            calls += 1
            if calls == 1 {
                return .response(status: 200, headers: ["Content-Length": "100000"], body: data.prefix(40_000),
                                 failAfterBody: URLError(.networkConnectionLost))
            }
            let start = request.value(forHTTPHeaderField: "Range") == nil ? 0 : 40_000
            return .response(status: 206, headers: ["Content-Range": "bytes \(start)-\(99_999)/100001"], body: data.suffix(100_000 - start))
        }
        let out = tmp.appendingPathComponent("x.ts")
        let q = queue()
        let f = file(size: data.count)
        do {
            try await q.download(f, to: out)
            XCTFail("first attempt must fail with the dropped connection")
        } catch {
            XCTAssertEqual(error as? RX5Error, .transport(.networkConnectionLost))
        }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: out.path + ".part")[.size] as? Int, 40_000,
                       "the partial file is kept for resuming")

        do {
            try await q.download(f, to: out)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? TransferError, .rangeMismatch("total 100001, expected 100000"))
        }
        assertNoFiles(in: tmp)
        let gets = StubURLProtocol.requests.filter { $0.method == "GET" && $0.url.path == path020A }
        XCTAssertEqual(gets.map(\.range), [nil, "bytes=40000-", nil], "resume, then exactly one restart from 0")
    }

    func testRestartFromZeroRecoversWhenTheSecondAttemptIsConsistent() async throws {
        let data = blob(100_000)
        let fake = try FakeRX5.withRealFixtures(files: [path020A: data])
        var firstGet = true
        StubURLProtocol.install { request in
            guard request.httpMethod != "HEAD", request.url?.path == self.path020A, request.value(forHTTPHeaderField: "Range") != nil else {
                if request.httpMethod != "HEAD", request.url?.path == self.path020A, firstGet {
                    firstGet = false
                    return .response(status: 200, headers: ["Content-Length": "100000"], body: data.prefix(40_000),
                                     failAfterBody: URLError(.networkConnectionLost))
                }
                return fake.reply(to: request)
            }
            return .response(status: 206, headers: ["Content-Range": "bytes 40000-99999/999999"], body: data.suffix(60_000))
        }
        let out = tmp.appendingPathComponent("x.ts")
        let q = queue()
        let f = file(size: data.count)
        do { try await q.download(f, to: out); XCTFail("first attempt must fail") } catch {}
        try await q.download(f, to: out)
        XCTAssertEqual(try Data(contentsOf: out), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + ".part"))
    }

    func testDownloadFailsWhenServerAnswers404MidWay() async throws {
        let data = blob(100_000)
        let fake = try FakeRX5.withRealFixtures(files: [path020A: data])
        var gets = 0
        StubURLProtocol.install { request in
            guard request.httpMethod != "HEAD", request.url?.path == self.path020A else { return fake.reply(to: request) }
            gets += 1
            if gets == 1 {
                return .response(status: 200, headers: ["Content-Length": "100000"], body: data.prefix(30_000),
                                 failAfterBody: URLError(.networkConnectionLost))
            }
            return .response(status: 404)
        }
        let out = tmp.appendingPathComponent("x.ts")
        let q = queue()
        let f = file(size: data.count)
        do { try await q.download(f, to: out); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? RX5Error, .transport(.networkConnectionLost))
        }
        do { try await q.download(f, to: out); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? TransferError, .notFound)
        }
        assertNoFiles(in: tmp)
    }

    func testResumeContinuesWithRangeAndProducesIdenticalFile() async throws {
        let data = blob(100_000)
        let fake = try FakeRX5.withRealFixtures(files: [path020A: data])
        var gets = 0
        StubURLProtocol.install { request in
            guard request.httpMethod != "HEAD", request.url?.path == self.path020A else { return fake.reply(to: request) }
            gets += 1
            if gets == 1 {
                return .response(status: 200, headers: ["Content-Length": "100000"], body: data.prefix(30_000),
                                 failAfterBody: URLError(.networkConnectionLost))
            }
            return fake.reply(to: request)
        }
        let out = tmp.appendingPathComponent("x.ts")
        let q = queue()
        let f = file(size: data.count)
        do { try await q.download(f, to: out); XCTFail("expected failure") } catch {}
        try await q.download(f, to: out)
        XCTAssertEqual(try Data(contentsOf: out), data)
        XCTAssertEqual(StubURLProtocol.requests.filter { $0.method == "GET" }.map(\.range), [nil, "bytes=30000-"])
    }

    func testServerIgnoringRangeOnResumeRestartsFromZero() async throws {
        let data = blob(100_000)
        let fake = try FakeRX5.withRealFixtures(files: [path020A: data])
        var gets = 0
        StubURLProtocol.install { request in
            guard request.httpMethod != "HEAD", request.url?.path == self.path020A else { return fake.reply(to: request) }
            gets += 1
            if gets == 1 {
                return .response(status: 200, headers: ["Content-Length": "100000"], body: data.prefix(30_000),
                                 failAfterBody: URLError(.networkConnectionLost))
            }
            return .response(status: 200, headers: ["Content-Length": "100000"], body: data) // Range ignored
        }
        let out = tmp.appendingPathComponent("x.ts")
        let q = queue()
        let f = file(size: data.count)
        do { try await q.download(f, to: out); XCTFail("expected failure") } catch {}
        try await q.download(f, to: out)
        XCTAssertEqual(try Data(contentsOf: out), data)
    }

    func testDownloadFailsWhenHeadContentLengthDiffersFromListedSize() async throws {
        let data = blob(100_000)
        try FakeRX5.withRealFixtures(files: [path020A: data]).install()
        let out = tmp.appendingPathComponent("x.ts")
        do {
            try await queue().download(file(size: 100_001), to: out)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? TransferError, .contentLengthMismatch(expected: 100_001, actual: 100_000))
        }
        XCTAssertEqual(StubURLProtocol.requests.map(\.method), ["HEAD"], "no body is downloaded after a size disagreement")
        assertNoFiles(in: tmp)
    }

    func testDownloadFailsOn404AndOtherStatuses() async throws {
        for (status, expected) in [(404, TransferError.notFound), (403, .badStatus(403)), (500, .badStatus(500))] {
            StubURLProtocol.install { _ in .response(status: status) }
            let out = tmp.appendingPathComponent("x.ts")
            do { try await queue().download(file(size: 1000), to: out); XCTFail("expected failure") } catch {
                XCTAssertEqual(error as? TransferError, expected)
            }
            assertNoFiles(in: tmp)
        }
    }

    func testDownloadFailsWhenBodyIsLongerThanListedSize() async throws {
        let data = blob(100_000)
        StubURLProtocol.install { request in
            request.httpMethod == "HEAD"
                ? .response(status: 200, headers: ["Content-Length": "100000"])
                : .response(status: 200, headers: ["Content-Length": "100000"], body: data + Data(repeating: 0, count: 10))
        }
        let out = tmp.appendingPathComponent("x.ts")
        do { try await queue().download(file(size: 100_000), to: out); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? TransferError, .moreThanExpected(expected: 100_000))
        }
        assertNoFiles(in: tmp)
    }

    func testDownloadRejectsDangerousFPATHWithoutAnyRequest() async throws {
        StubURLProtocol.install { _ in .response(status: 200) }
        let bad = RecordingFileFixture.withFPATH(#"A:\Novatek\Movie\x.TS?del=1"#, in: file(size: 10))
        do { try await queue().download(bad, to: tmp.appendingPathComponent("x.ts")); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? FilePathError, .forbiddenCharacter("?"))
        }
        do { _ = try await queue().fetchHead(of: bad); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? FilePathError, .forbiddenCharacter("?"))
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 0)
    }

    func testCancelledDownloadKeepsPartialFileAndCreatesNoOutput() async throws {
        let data = blob(2_000_000)
        try FakeRX5.withRealFixtures(files: [path020A: data]).install()
        let out = tmp.appendingPathComponent("x.ts")
        let q = queue()
        let f = file(size: data.count)
        let task = Task { try await q.download(f, to: out) }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do { try await task.value; XCTFail("expected cancellation") } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        // The queue is usable again afterwards.
        try await q.download(f, to: out)
        XCTAssertEqual(try Data(contentsOf: out), data)
    }

    // MARK: thumbnail range fetch

    func testFetchHeadFailsWhenContentRangeTotalDiffersFromListedSize() async throws {
        // What the file that is still being recorded looks like: pre-allocated 8 MiB length.
        let data = blob(500_000)
        StubURLProtocol.install { _ in
            .response(status: 206, headers: ["Content-Range": "bytes 0-262143/8388608"], body: data.prefix(262_144))
        }
        do { _ = try await queue().fetchHead(of: file(size: 500_000)); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? TransferError, .rangeMismatch("total 8388608, expected 500000"))
        }
    }

    func testFetchHeadFailsWhenServerIgnoresRange() async throws {
        let data = blob(500_000)
        StubURLProtocol.install { _ in .response(status: 200, headers: ["Content-Length": "500000"], body: data) }
        do { _ = try await queue().fetchHead(of: file(size: 500_000)); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? TransferError, .badStatus(200))
        }
    }

    func testFetchHeadFailsOnShortBody() async throws {
        let data = blob(500_000)
        StubURLProtocol.install { _ in
            .response(status: 206, headers: ["Content-Range": "bytes 0-262143/500000"], body: data.prefix(128))
        }
        do { _ = try await queue().fetchHead(of: file(size: 500_000)); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? TransferError, .shortBody(expected: 262_144, received: 128))
        }
    }

    // MARK: heartbeat

    func testHeartbeatNeedsTwoConsecutiveFailuresToReportDisconnected() async throws {
        let script = Script([true, false, true, false, false, false, true])
        let heartbeat = Heartbeat(interval: .milliseconds(5)) {
            if !script.next() { throw URLError(.timedOut) }
        }
        heartbeat.start()
        var states: [ConnectionState] = []
        for await state in heartbeat.states {
            states.append(state)
            if states.count == 3 { break }
        }
        heartbeat.stop()
        // ok, fail (1 failure only: no change), ok, fail, fail -> disconnected, fail, ok -> connected again
        XCTAssertEqual(states, [.connected, .disconnected, .connected])
    }

    func testHeartbeatThroughClientReportsDisconnectedWhenRecorderStopsAnswering() async throws {
        let alive = Flag(true)
        let fake = try FakeRX5.withRealFixtures()
        StubURLProtocol.install { request in alive.value ? fake.reply(to: request) : .failure(URLError(.timedOut)) }
        let heartbeat = Heartbeat(client: client(), interval: .milliseconds(10))
        heartbeat.start()
        var iterator = heartbeat.states.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first, .connected)
        alive.value = false
        let second = await iterator.next()
        XCTAssertEqual(second, .disconnected)
        heartbeat.stop()
        let beats = StubURLProtocol.requests.filter { $0.url.query == "custom=1&cmd=3016" }
        XCTAssertGreaterThanOrEqual(beats.count, 3)
    }
}

private enum RecordingFileFixture {
    /// RecordingFile has no public memberwise init; re-parse a list with a doctored FPATH instead.
    static func withFPATH(_ fpath: String, in file: RecordingFile) -> RecordingFile {
        let xml = """
        <LIST><ALLFile><File><NAME>\(file.name)</NAME><FPATH>\(fpath)</FPATH><SIZE>\(file.size)</SIZE>\
        <TIMECODE>1</TIMECODE><TIME>2026/11/16 08:08:34</TIME><ATTR>32</ATTR></File></ALLFile></LIST>
        """
        return try! RecordingFile.parseList(Data(xml.utf8), timeZone: TimeZone(identifier: "Asia/Taipei")!)[0]
    }
}

private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool]
    init(_ values: [Bool]) { self.values = values }
    /// Repeats the last value when exhausted.
    func next() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return values.count > 1 ? values.removeFirst() : values[0]
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ v: Bool) { stored = v }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
