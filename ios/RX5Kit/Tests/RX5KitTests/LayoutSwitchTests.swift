import CoreGraphics
import ImageIO
import XCTest
@testable import RX5Kit

/// 3028, the one approved write: exact URL, gates, skip, and the polled read-back.
final class LayoutSwitchTests: XCTestCase {
    /// A recorder whose 3028 value changes `appliesAfterReads` 3014 reads after a successful write.
    private final class FakeRecorder: @unchecked Sendable {
        let lock = NSLock()
        var workMode = "1"
        var layout = "2"
        var writeStatus = "0"
        var writeEchoCmd = "3028"
        /// nil = the write never shows up in 3014.
        var appliesAfterReads: Int? = 0
        /// 3014 reads after the write that answer HTTP 404 (a dropped read while polling).
        var failingReadsAfterWrite = 0
        private var pending: String?
        private var readsSinceWrite = 0

        func reply(to request: URLRequest) -> Reply {
            lock.lock(); defer { lock.unlock() }
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let cmd = items.first { $0.name == "cmd" }?.value
            switch cmd {
            case "3037":
                return xml("<Function><Cmd>3037</Cmd><Status>0</Status><Value>\(workMode)</Value></Function>")
            case "3014":
                if pending != nil, failingReadsAfterWrite > 0 {
                    failingReadsAfterWrite -= 1
                    return .response(status: 404)
                }
                if let pending, let after = appliesAfterReads {
                    if readsSinceWrite >= after { layout = pending; self.pending = nil }
                    readsSinceWrite += 1
                }
                return xml("<Function><Cmd>2016</Cmd><Status>1</Status><Cmd>3028</Cmd><Status>\(layout)</Status></Function>")
            case "3028":
                if writeStatus == "0" {
                    pending = items.first { $0.name == "par" }?.value
                    readsSinceWrite = 0
                }
                return xml("<Function><Cmd>\(writeEchoCmd)</Cmd><Status>\(writeStatus)</Status></Function>")
            default:
                return .response(status: 404)
            }
        }

        private func xml(_ body: String) -> Reply {
            .response(status: 200, headers: ["Content-Type": "text/xml"], body: Data(body.utf8))
        }
    }

    private var fake: FakeRecorder!

    override func setUp() {
        fake = FakeRecorder()
        let fake = fake!
        StubURLProtocol.install { fake.reply(to: $0) }
    }

    private func client() -> RX5Client {
        RX5Client(configuration: StubURLProtocol.configuration())
    }

    private func switchTo(_ layout: LiveLayout, timeout: Duration = .milliseconds(300)) async throws -> Bool {
        try await client().switchLiveLayout(to: layout, pollInterval: .milliseconds(20), confirmTimeout: timeout)
    }

    private var writeURLs: [String] {
        StubURLProtocol.requests.map(\.url.absoluteString).filter { $0.contains("par=") }
    }

    private var commands: [String] {
        StubURLProtocol.requests.compactMap {
            URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cmd" }?.value
        }
    }

    // MARK: URL

    func testWriteURLIsExactForEveryLayout() {
        let endpoint = RX5Endpoint()
        for (layout, par) in [(LiveLayout.frontOnly, 0), (.rearOnly, 1), (.frontLarge, 2), (.rearLarge, 3)] {
            XCTAssertEqual(endpoint.commandURL(WriteCommand.liveLayout(layout)).absoluteString,
                           "http://192.168.1.254/?custom=1&cmd=3028&par=\(par)")
        }
    }

    // MARK: flow

    func testSwitchSendsOneWriteAfterGateAndConfirmsWithReadBack() async throws {
        let wrote = try await switchTo(.rearOnly)
        XCTAssertTrue(wrote)
        XCTAssertEqual(writeURLs, ["http://192.168.1.254/?custom=1&cmd=3028&par=1"])
        XCTAssertEqual(commands, ["3037", "3014", "3028", "3014"], "gate, skip check, write, one confirming read")
        XCTAssertEqual(fake.layout, "1")
    }

    func testAlreadySetLayoutSendsNoWrite() async throws {
        let wrote = try await switchTo(.frontLarge)
        XCTAssertFalse(wrote)
        XCTAssertEqual(writeURLs, [])
        XCTAssertEqual(commands, ["3037", "3014"])
    }

    func testPlaybackModeSendsNoWrite() async throws {
        fake.workMode = "3"
        do {
            _ = try await switchTo(.rearOnly)
            XCTFail("expected notInRecordingMode")
        } catch let error as LayoutSwitchError {
            XCTAssertEqual(error, .notInRecordingMode(workMode: 3))
        }
        XCTAssertEqual(writeURLs, [])
        XCTAssertEqual(commands, ["3037"])
    }

    func testSlowReadBackIsNotReportedAsFailure() async throws {
        fake.appliesAfterReads = 2 // 3014 still shows the old value twice, then the new one
        let wrote = try await switchTo(.rearLarge)
        XCTAssertTrue(wrote)
        XCTAssertEqual(commands, ["3037", "3014", "3028", "3014", "3014", "3014"])
        XCTAssertEqual(writeURLs.count, 1, "the write is never repeated while waiting")
    }

    func testFailedReadWhilePollingKeepsWaiting() async throws {
        fake.failingReadsAfterWrite = 1
        let wrote = try await switchTo(.rearOnly)
        XCTAssertTrue(wrote)
        XCTAssertEqual(commands, ["3037", "3014", "3028", "3014", "3014"], "the 404 read is followed by another poll")
        XCTAssertEqual(writeURLs.count, 1)
    }

    func testReadBackThatNeverChangesThrowsNotApplied() async throws {
        fake.appliesAfterReads = nil
        do {
            _ = try await switchTo(.frontOnly, timeout: .milliseconds(100))
            XCTFail("expected notApplied")
        } catch let error as LayoutSwitchError {
            XCTAssertEqual(error, .notApplied(requested: .frontOnly, reported: "2"))
        }
        XCTAssertEqual(writeURLs.count, 1)
        XCTAssertGreaterThanOrEqual(commands.filter { $0 == "3014" }.count, 3, "polled more than once before giving up")
    }

    func testRejectedWriteThrowsCommandFailedAndDoesNotPoll() async throws {
        fake.writeStatus = "-1"
        do {
            _ = try await switchTo(.rearOnly)
            XCTFail("expected commandFailed")
        } catch let error as RX5Error {
            XCTAssertEqual(error, .commandFailed(command: 3028, status: -1))
        }
        XCTAssertEqual(commands, ["3037", "3014", "3028"])
    }

    func testWrongEchoedCommandThrowsParse() async throws {
        fake.writeEchoCmd = "3016"
        do {
            _ = try await switchTo(.rearOnly)
            XCTFail("expected parse error")
        } catch let error as RX5Error {
            XCTAssertEqual(error, .parse("asked for 3028, got 3016"))
        }
        XCTAssertEqual(commands, ["3037", "3014", "3028"])
    }

    // MARK: view mode

    func testStackedNeedsFrontLargeOnTheDevice() {
        XCTAssertEqual(LiveViewMode.resolve(prefersStacked: true, device: .frontLarge), .stacked)
        XCTAssertEqual(LiveViewMode.resolve(prefersStacked: false, device: .frontLarge), .frontLarge)
        XCTAssertEqual(LiveViewMode.resolve(prefersStacked: true, device: .rearLarge), .rearLarge)
        XCTAssertEqual(LiveViewMode.resolve(prefersStacked: true, device: .frontOnly), .frontOnly)
        XCTAssertEqual(LiveViewMode.resolve(prefersStacked: true, device: .rearOnly), .rearOnly)
        XCTAssertNil(LiveViewMode.resolve(prefersStacked: true, device: nil))
    }

    func testEachModeNeedsItsLayout() {
        XCTAssertEqual(LiveViewMode.allCases.map(\.requiredLayout),
                       [.frontLarge, .rearLarge, .frontLarge, .frontOnly, .rearOnly])
    }

    // MARK: inset geometry

    func testInsetRectIsTopLeftQuarter() {
        XCTAssertEqual(LiveLayout.insetRect(frameWidth: 640, frameHeight: 360), CGRect(x: 0, y: 0, width: 320, height: 180))
    }

    /// On the real mode-2 frame the inset's right and bottom borders are sharp edges, unlike lines nearby.
    func testInsetRectMatchesTheRealPiPFrame() throws {
        let data = try Fixture.data("mjpeg_now.jpg") as CFData
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 640)
        XCTAssertEqual(image.height, 360)
        let rect = LiveLayout.insetRect(frameWidth: image.width, frameHeight: image.height)
        let gray = grayPixels(image)
        func at(_ x: Int, _ y: Int) -> Double { Double(gray[y * image.width + x]) }

        let edgeX = Int(rect.maxX)
        let rightEdge = (0..<Int(rect.maxY)).map { abs(at(edgeX - 1, $0) - at(edgeX, $0)) }.reduce(0, +) / rect.height
        let nearbyX = (0..<Int(rect.maxY)).map { abs(at(edgeX - 41, $0) - at(edgeX - 40, $0)) }.reduce(0, +) / rect.height
        let edgeY = Int(rect.maxY)
        let bottomEdge = (0..<Int(rect.maxX)).map { abs(at($0, edgeY - 1) - at($0, edgeY)) }.reduce(0, +) / rect.width
        let nearbyY = (0..<Int(rect.maxX)).map { abs(at($0, edgeY - 31) - at($0, edgeY - 30)) }.reduce(0, +) / rect.width
        XCTAssertGreaterThan(rightEdge, nearbyX * 3, "right border of the inset")
        XCTAssertGreaterThan(bottomEdge, nearbyY * 3, "bottom border of the inset")
    }

    private func grayPixels(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        let context = CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }
}
