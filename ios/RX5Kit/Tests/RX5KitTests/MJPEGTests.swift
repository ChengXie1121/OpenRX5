import XCTest
@testable import RX5Kit

final class MJPEGTests: XCTestCase {
    private let boundary = "arflebarfle"

    private func jpeg(_ marker: UInt8, size: Int) -> Data {
        var d = Data([0xFF, 0xD8])
        d.append(Data(repeating: marker, count: size))
        d.append(contentsOf: [0xFF, 0xD9])
        return d
    }

    private func part(_ body: Data, withLength: Bool, leadingCRLF: Bool = true) -> Data {
        var d = Data()
        d.append(Data(((leadingCRLF ? "\r\n" : "") + "--\(boundary)\r\nContent-Type: image/jpeg\r\n").utf8))
        if withLength { d.append(Data("Content-Length: \(body.count)\r\n".utf8)) }
        d.append(Data("\r\n".utf8))
        d.append(body)
        return d
    }

    private func parse(_ body: Data, chunk: Int) throws -> [Data] {
        var parser = MJPEGParser(boundary: boundary)
        var frames: [Data] = []
        var pos = 0
        while pos < body.count {
            let end = min(body.count, pos + chunk)
            frames += try parser.feed(body[pos ..< end])
            pos = end
        }
        return frames
    }

    func testBoundaryIsReadFromContentType() {
        XCTAssertEqual(MJPEGParser.boundary(fromContentType: "multipart/x-mixed-replace;boundary=arflebarfle"), "arflebarfle")
        XCTAssertEqual(MJPEGParser.boundary(fromContentType: "multipart/x-mixed-replace; boundary=\"abc\""), "abc")
        XCTAssertEqual(MJPEGParser.boundary(fromContentType: "Multipart/X-Mixed-Replace; Boundary=xyz; charset=utf-8"), "xyz")
        XCTAssertNil(MJPEGParser.boundary(fromContentType: "image/jpeg"))
        XCTAssertNil(MJPEGParser.boundary(fromContentType: "multipart/x-mixed-replace"))
    }

    func testSyntheticStreamWithContentLengthSplitAtEveryChunkSize() throws {
        let frames = [jpeg(0x11, size: 300), jpeg(0x22, size: 5000), jpeg(0x33, size: 1)]
        let body = frames.map { part($0, withLength: true) }.reduce(Data(), +)
        for chunk in [1, 2, 7, 13, 64, 1000, body.count] {
            XCTAssertEqual(try parse(body, chunk: chunk), frames, "chunk size \(chunk)")
        }
    }

    func testSyntheticStreamWithoutContentLengthFindsFramesByBoundary() throws {
        let frames = [jpeg(0x44, size: 100), jpeg(0x55, size: 4000)]
        // Without Content-Length a frame is only complete once the next boundary arrives.
        let body = frames.map { part($0, withLength: false) }.reduce(Data(), +) + Data("\r\n--\(boundary)--\r\n".utf8)
        for chunk in [1, 5, 33, 999, body.count] {
            XCTAssertEqual(try parse(body, chunk: chunk), frames, "chunk size \(chunk)")
        }
    }

    func testIncompleteFrameIsNotEmittedUntilComplete() throws {
        let frame = jpeg(0x66, size: 2000)
        let wire = part(frame, withLength: true)
        var parser = MJPEGParser(boundary: boundary)
        XCTAssertEqual(try parser.feed(wire.prefix(wire.count - 1)), [])
        XCTAssertEqual(try parser.feed(wire.suffix(1)), [frame])
    }

    func testRealDeviceFrameSurvivesTheMultipartRoundTrip() throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        XCTAssertEqual(real.count, 6311)
        XCTAssertEqual(Array(real.prefix(2)), [0xFF, 0xD8])
        let body = part(real, withLength: true) + part(real, withLength: false) + part(real, withLength: true)
        let frames = try parse(body, chunk: 1500)
        XCTAssertEqual(frames.count, 3)
        XCTAssertTrue(frames.allSatisfy { $0 == real })
    }

    func testGarbageAfterTheBoundaryIsRejected() {
        let wire = part(Data("not a jpeg".utf8), withLength: true)
        var parser = MJPEGParser(boundary: boundary)
        XCTAssertThrowsError(try parser.feed(wire)) { XCTAssertEqual($0 as? MJPEGError, .notJPEG) }
    }

    func testNegativePartContentLengthIsAnErrorNotACrash() {
        var wire = Data("\r\n--\(boundary)\r\nContent-Type: image/jpeg\r\nContent-Length: -5\r\n\r\n".utf8)
        wire.append(jpeg(0x12, size: 10))
        var parser = MJPEGParser(boundary: boundary)
        XCTAssertThrowsError(try parser.feed(wire)) { XCTAssertEqual($0 as? MJPEGError, .badResponse("bad part Content-Length")) }
    }

    func testBytesBeforeTheFirstBoundaryAreIgnored() throws {
        let frame = jpeg(0x77, size: 50)
        XCTAssertEqual(try parse(Data("preamble".utf8) + part(frame, withLength: true), chunk: 3), [frame])
    }

    // MARK: stream with reconnect (fake transport)

    private var multipartType: String { "Content-Type: multipart/x-mixed-replace;boundary=\(boundary)" }

    private func stream(_ fake: FakeLiveTransport, errors: ErrorLog? = nil,
                        endpoint: RX5Endpoint = RX5Endpoint()) -> MJPEGStream {
        MJPEGStream(endpoint: endpoint, backoff: [.milliseconds(20)], transport: fake.transport,
                    onError: errors.map { log in { @Sendable error in log.add(error) } })
    }

    private func take(_ count: Int, from stream: MJPEGStream) async -> [Data] {
        var frames: [Data] = []
        for await frame in stream.frames() {
            frames.append(frame)
            if frames.count == count { break }
        }
        return frames
    }

    func testRequestBytesAreExactlyTheFieldProvenGET() {
        let expected = "GET / HTTP/1.1\r\nHost: 192.168.1.254:8192\r\nUser-Agent: Python-urllib/3.12\r\n"
            + "Accept-Encoding: identity\r\nConnection: close\r\n\r\n"
        XCTAssertEqual(String(decoding: RX5Endpoint().liveStreamRequest, as: UTF8.self), expected)
        XCTAssertEqual(RX5Endpoint().livePort, 8192, "production port must stay 8192")
    }

    func testStreamReconnectsWithBackoffAfterFailures() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        let body = part(real, withLength: true) + part(real, withLength: true)
        let fake = FakeLiveTransport { attempt in
            switch attempt {
            case 1: return .failure(RX5Error.transport(.networkConnectionLost)) // recorder refuses an immediate reconnect
            case 2: return .bytes([FakeLiveTransport.response(headers: ["Content-Type: text/html"], body: Data("<html/>".utf8))])
            // Held open: the stream must not end (and report) before the consumer stops.
            default: return .bytesThenHold([FakeLiveTransport.response(headers: [self.multipartType], body: body)])
            }
        }
        let errors = ErrorLog()
        let frames = await take(2, from: stream(fake, errors: errors))
        XCTAssertEqual(frames, [real, real])
        XCTAssertEqual(errors.all.count, 2, "\(errors.all)")
        XCTAssertEqual(errors.all[0] as? RX5Error, .transport(.networkConnectionLost))
        XCTAssertEqual(errors.all[1] as? MJPEGError, .badResponse("unexpected Content-Type text/html"))
        XCTAssertEqual(fake.opened.count, 3)
        for opened in fake.opened {
            XCTAssertEqual(opened.host, "192.168.1.254")
            XCTAssertEqual(opened.port, 8192)
            XCTAssertEqual(opened.request, RX5Endpoint().liveStreamRequest)
        }
    }

    func testStreamReconnectsAfterServerClosesTheConnection() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        let fake = FakeLiveTransport { _ in
            .bytes([FakeLiveTransport.response(headers: [self.multipartType], body: self.part(real, withLength: true))])
        }
        let errors = ErrorLog()
        let frames = await take(3, from: stream(fake, errors: errors))
        XCTAssertEqual(frames, [real, real, real])
        XCTAssertEqual(fake.opened.count, 3, "one connection per frame: each ended and was re-opened")
        XCTAssertEqual(errors.all.first as? MJPEGError, .badResponse("stream ended"))
        XCTAssertEqual(fake.maxSimultaneous, 1)
        // The fake also closes itself when its script runs out, so maxSimultaneous alone does not prove
        // the stream cleans up: the stream itself must cancel every connection it finished with.
        XCTAssertTrue(fake.opened.prefix(2).allSatisfy { $0.connection.cancelled }, "stream must cancel each ended connection")
    }

    func testHeadersSplitAcrossReadsAndBodyInTheSameReadAsTheHeaders() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        // Headers and the first frame in one buffer, then cut into odd pieces: the first frame's bytes
        // ride along with the end of the headers and must reach the parser.
        let wire = FakeLiveTransport.response(headers: ["Server: eCos/1.0", "Connection: close", multipartType],
                                              body: part(real, withLength: true) + part(real, withLength: false))
            + Data("\r\n--\(boundary)--\r\n".utf8)
        for size in [1, 3, 17, wire.count] {
            var chunks: [Data] = []
            var pos = 0
            while pos < wire.count { chunks.append(Data(wire[pos ..< min(wire.count, pos + size)])); pos += size }
            let fake = FakeLiveTransport { _ in .bytes(chunks) }
            let frames = await take(2, from: stream(fake))
            XCTAssertEqual(frames, [real, real], "chunk size \(size)")
        }
    }

    func testConsumerStoppingCancelsTheOpenConnection() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        let fake = FakeLiveTransport { _ in
            .bytesThenHold([FakeLiveTransport.response(headers: [self.multipartType], body: self.part(real, withLength: true))])
        }
        let frames = await take(1, from: stream(fake))
        XCTAssertEqual(frames, [real])
        let connection = try XCTUnwrap(fake.opened.first?.connection)
        for _ in 0..<200 where !connection.cancelled { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(connection.cancelled, "the held-open connection must be closed when iteration stops")
        // Wait well past the 20 ms backoff: a wrong reconnect after cancel would happen only after it.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(fake.opened.count, 1, "no reconnect after the consumer stopped")
    }

    func testSingleJPEGResponseIsShownAsFramesWithoutErrors() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        let fake = FakeLiveTransport { _ in .bytes([FakeLiveTransport.response(headers: ["Content-Type: image/jpeg"], body: real)]) }
        let errors = ErrorLog()
        let frames = await take(2, from: stream(fake, errors: errors))
        XCTAssertEqual(frames, [real, real])
        XCTAssertTrue(errors.all.isEmpty, "a still per request is a valid fallback, not an error: \(errors.all)")
        XCTAssertEqual(fake.opened.count, 2)
    }

    func testSingleJPEGWithContentLengthDoesNotWaitForTheClose() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        // The server keeps the socket open after the still; Content-Length says where it ends.
        let fake = FakeLiveTransport { _ in
            .bytesThenHold([FakeLiveTransport.response(headers: ["Content-Type: image/jpeg", "Content-Length: \(real.count)"],
                                                       body: real + Data("junk".utf8))])
        }
        let frames = await take(2, from: stream(fake))
        XCTAssertEqual(frames, [real, real])
        XCTAssertTrue(fake.opened.allSatisfy { $0.connection.cancelled })
    }

    func testSingleResponseThatIsNotAJPEGIsAnError() async throws {
        let fake = FakeLiveTransport { _ in .bytes([FakeLiveTransport.response(headers: ["Content-Type: image/jpeg"], body: Data("<html/>".utf8))]) }
        let errors = ErrorLog()
        let consumer = Task { for await _ in self.stream(fake, errors: errors).frames() {} }
        try await errors.wait()
        consumer.cancel()
        XCTAssertEqual(errors.all.first as? MJPEGError, .badResponse("still is not a JPEG"))
    }

    func testOversizedStillIsRejected() async throws {
        let fake = FakeLiveTransport { _ in
            .bytes([FakeLiveTransport.response(headers: ["Content-Type: image/jpeg"], body: Data([0xFF, 0xD8])),
                    Data(count: MJPEGStream.maxStillBytes)])
        }
        let errors = ErrorLog()
        let consumer = Task { for await _ in self.stream(fake, errors: errors).frames() {} }
        try await errors.wait()
        consumer.cancel()
        XCTAssertEqual(errors.all.first as? MJPEGError, .badResponse("still image too large"))
    }

    func testNegativeOrGarbageStillContentLengthIsAnErrorNotACrash() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        for value in ["-1", "abc", ""] {
            let fake = FakeLiveTransport { _ in
                .bytes([FakeLiveTransport.response(headers: ["Content-Type: image/jpeg", "Content-Length: \(value)"], body: real)])
            }
            let errors = ErrorLog()
            let consumer = Task { for await _ in self.stream(fake, errors: errors).frames() {} }
            try await errors.wait()
            consumer.cancel()
            XCTAssertEqual(errors.all.first as? MJPEGError, .badResponse("bad Content-Length"), "Content-Length: \(value)")
        }
    }

    func testNegativePartContentLengthInTheStreamIsAnErrorNotACrash() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        let wire = FakeLiveTransport.response(headers: [multipartType], body:
            Data("--\(boundary)\r\nContent-Type: image/jpeg\r\nContent-Length: -5\r\n\r\n".utf8) + real)
        let fake = FakeLiveTransport { _ in .bytes([wire]) }
        let errors = ErrorLog()
        let consumer = Task { for await _ in self.stream(fake, errors: errors).frames() {} }
        try await errors.wait()
        consumer.cancel()
        XCTAssertEqual(errors.all.first as? MJPEGError, .badResponse("bad part Content-Length"))
    }

    func testRedirectIsAnErrorAndItsLocationIsNeverRequested() async throws {
        let evil = "http://192.168.1.254/?custom=1&cmd=2001&par=0"
        let fake = FakeLiveTransport { _ in .bytes([FakeLiveTransport.response("302 Found", headers: ["Location: \(evil)"])]) }
        let errors = ErrorLog()
        let consumer = Task { for await _ in self.stream(fake, errors: errors).frames() {} }
        try await errors.wait(for: 2)
        consumer.cancel()
        XCTAssertEqual(errors.all.first as? RX5Error, .http(statusCode: 302))
        XCTAssertGreaterThanOrEqual(fake.opened.count, 2)
        for opened in fake.opened {
            XCTAssertEqual(opened.port, 8192)
            XCTAssertEqual(opened.request, RX5Endpoint().liveStreamRequest, "only the fixed GET is ever sent")
        }
    }

    func testMalformedResponsesAreErrors() async throws {
        let cases: [(Data, MJPEGError)] = [
            (Data(), .badResponse("empty response")),
            (Data("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\n".utf8), .badResponse("connection closed inside the response headers")),
            (Data("HTTP/1.1 200 OK\r\nX: ".utf8) + Data(repeating: 0x61, count: 9000), .badResponse("response headers too long")),
            (Data("ICY 200 OK\r\n\r\n".utf8), .badResponse("bad status line ICY 200 OK")),
            (FakeLiveTransport.response(headers: [multipartType, "Transfer-Encoding: chunked"]), .badResponse("unsupported Transfer-Encoding chunked")),
            (FakeLiveTransport.response(headers: []), .badResponse("unexpected Content-Type ")),
        ]
        for (wire, expected) in cases {
            let fake = FakeLiveTransport { _ in .bytes(wire.isEmpty ? [] : [wire]) }
            let errors = ErrorLog()
            let consumer = Task { for await _ in self.stream(fake, errors: errors).frames() {} }
            try await errors.wait()
            consumer.cancel()
            XCTAssertEqual(errors.all.first as? MJPEGError, expected)
        }
    }

    func testNon200StatusesAreHTTPErrors() async throws {
        for status in ["404 Not Found", "500 Internal Server Error", "204 No Content", "301 Moved Permanently"] {
            let fake = FakeLiveTransport { _ in .bytes([FakeLiveTransport.response(status, headers: [self.multipartType])]) }
            let errors = ErrorLog()
            let consumer = Task { for await _ in self.stream(fake, errors: errors).frames() {} }
            try await errors.wait()
            consumer.cancel()
            XCTAssertEqual(errors.all.first as? RX5Error, .http(statusCode: Int(status.prefix(3))!))
        }
    }
}
