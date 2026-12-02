import XCTest
@testable import RX5Kit

/// Read-only guarantee: a 3xx from the device must never make the kit request the
/// `Location`, because a redirect to `...TS?del=1` or `cmd=2001&par=0` would be a write.
final class RedirectTests: XCTestCase {
    private let path = "/Novatek/Movie/2026_1116_080736_020A.TS"
    private let writeCommand = "http://192.168.1.254/?custom=1&cmd=2001&par=0"
    private let deleteFile = "http://192.168.1.254/Novatek/Movie/2026_1116_080736_020A.TS?del=1"
    private var tmp: URL!

    override func setUpWithError() throws { tmp = try makeTempDirectory() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    private func file() -> RecordingFile {
        let xml = """
        <LIST><ALLFile><File><NAME>2026_1116_080736_020A.TS</NAME><FPATH>A:\\Novatek\\Movie\\2026_1116_080736_020A.TS</FPATH>\
        <SIZE>1000</SIZE><TIMECODE>1</TIMECODE><TIME>2026/11/16 08:08:34</TIME><ATTR>32</ATTR></File></ALLFile></LIST>
        """
        return try! RecordingFile.parseList(Data(xml.utf8), timeZone: TimeZone(identifier: "Asia/Taipei")!)[0]
    }

    /// Redirects every request except the ones the redirect would have produced, which would succeed.
    private func installRedirect(to location: String, onlyMethod: String? = nil) {
        StubURLProtocol.install { request in
            let text = request.url!.absoluteString
            if text.contains("par=") || text.contains("del") { return .response(status: 200, body: Data(count: 1000)) }
            if let onlyMethod, request.httpMethod != onlyMethod {
                return .response(status: 200, headers: ["Content-Length": "1000"], body: Data(count: 1000))
            }
            return .redirect(status: 302, location: location)
        }
    }

    private func assertNothingForbiddenWasRequested(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(StubURLProtocol.requests.isEmpty, file: file, line: line)
        for request in StubURLProtocol.requests {
            let text = request.url.absoluteString
            XCTAssertFalse(text.contains("par="), text, file: file, line: line)
            XCTAssertFalse(text.contains("del"), text, file: file, line: line)
        }
    }

    func testCommandRequestRefusesRedirectToWriteCommand() async throws {
        installRedirect(to: writeCommand)
        let client = RX5Client(configuration: StubURLProtocol.configuration())
        do {
            try await client.heartbeat()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? RX5Error, .http(statusCode: 302))
        }
        XCTAssertEqual(StubURLProtocol.requests.map(\.url.absoluteString), ["http://192.168.1.254/?custom=1&cmd=3016"])
        assertNothingForbiddenWasRequested()
    }

    func testCommandRequestRefusesRedirectToDeleteURL() async throws {
        installRedirect(to: deleteFile)
        let client = RX5Client(configuration: StubURLProtocol.configuration())
        do {
            _ = try await client.listRecordings()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? RX5Error, .http(statusCode: 302))
        }
        assertNothingForbiddenWasRequested()
    }

    func testHeadOfDownloadRefusesRedirect() async throws {
        for location in [writeCommand, deleteFile] {
            installRedirect(to: location)
            let queue = FileTransferQueue(configuration: StubURLProtocol.configuration())
            let destination = tmp.appendingPathComponent("a.ts")
            do {
                try await queue.download(file(), to: destination)
                XCTFail("expected an error")
            } catch {
                XCTAssertEqual(error as? TransferError, .badStatus(302))
            }
            XCTAssertEqual(StubURLProtocol.requests.map(\.method), ["HEAD"])
            assertNothingForbiddenWasRequested()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tmp.path), [])
        }
    }

    func testGETOfDownloadRefusesRedirect() async throws {
        for location in [writeCommand, deleteFile] {
            installRedirect(to: location)
            // HEAD answers normally, only the GET is redirected.
            StubURLProtocol.install { request in
                let text = request.url!.absoluteString
                if text.contains("par=") || text.contains("del") { return .response(status: 200, body: Data(count: 1000)) }
                if request.httpMethod == "HEAD" { return .response(status: 200, headers: ["Content-Length": "1000"]) }
                return .redirect(status: 302, location: location)
            }
            let queue = FileTransferQueue(configuration: StubURLProtocol.configuration())
            let destination = tmp.appendingPathComponent("b.ts")
            do {
                try await queue.download(file(), to: destination)
                XCTFail("expected an error")
            } catch {
                XCTAssertEqual(error as? TransferError, .badStatus(302))
            }
            XCTAssertEqual(StubURLProtocol.requests.map(\.method), ["HEAD", "GET"])
            assertNothingForbiddenWasRequested()
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testFetchHeadRefusesRedirect() async throws {
        for location in [writeCommand, deleteFile] {
            installRedirect(to: location)
            let queue = FileTransferQueue(configuration: StubURLProtocol.configuration())
            do {
                _ = try await queue.fetchHead(of: file())
                XCTFail("expected an error")
            } catch {
                XCTAssertEqual(error as? TransferError, .badStatus(302))
            }
            XCTAssertEqual(StubURLProtocol.requests.map(\.method), ["GET"])
            assertNothingForbiddenWasRequested()
        }
    }
}
