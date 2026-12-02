import Darwin
import Foundation
import XCTest
@testable import RX5Kit

/// A blocking BSD-socket HTTP server on 127.0.0.1 with an ephemeral port. Each accepted connection
/// reads the request head, records it, and is handed to `handler` on its own thread.
final class LocalSocketServer: @unchecked Sendable {
    final class Client {
        let fd: Int32
        let request: Data
        init(fd: Int32, request: Data) { self.fd = fd; self.request = request }

        func write(_ data: Data) {
            data.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count {
                    let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                    if n <= 0 { return }
                    sent += n
                }
            }
        }

        func write(_ text: String) { write(Data(text.utf8)) }

        /// True once the peer closed (recv returns 0 or a reset) within `timeout`.
        func waitForPeerClose(timeout: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            var buffer = [UInt8](repeating: 0, count: 4096)
            while Date() < deadline {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&pfd, 1, 50) > 0 else { continue }
                let n = recv(fd, &buffer, buffer.count, 0)
                if n == 0 { return true }
                if n < 0 { return errno != EAGAIN && errno != EINTR }
            }
            return false
        }
    }

    let port: Int
    private let listenFD: Int32
    private let lock = NSLock()
    private var running = true
    private var _requests: [Data] = []
    private var _open = 0
    private var _maxOpen = 0
    private var _peerClosed = 0
    private var _accepted = 0
    private let handler: (Client, LocalSocketServer) -> Void

    init(handler: @escaping (Client, LocalSocketServer) -> Void) throws {
        self.handler = handler
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); throw POSIXError(.EADDRINUSE) }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        port = Int(UInt16(bigEndian: addr.sin_port))
        listenFD = fd
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    var requests: [Data] { lock.lock(); defer { lock.unlock() }; return _requests }
    var connectionCount: Int { requests.count }
    var maxSimultaneous: Int { lock.lock(); defer { lock.unlock() }; return _maxOpen }
    /// Connections accepted (counted at accept, before the request is read).
    var acceptCount: Int { lock.lock(); defer { lock.unlock() }; return _accepted }
    var peerClosedCount: Int { lock.lock(); defer { lock.unlock() }; return _peerClosed }
    func notePeerClosed() { lock.lock(); _peerClosed += 1; lock.unlock() }

    func stop() {
        lock.lock(); running = false; lock.unlock()
        close(listenFD)
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private func acceptLoop() {
        while isRunning {
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 50) > 0 else { continue }
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { continue }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            lock.lock(); _accepted += 1; _open += 1; _maxOpen = max(_maxOpen, _open); lock.unlock()
            Thread.detachNewThread { [self] in serve(fd) }
        }
    }

    private func serve(_ fd: Int32) {
        defer {
            close(fd)
            lock.lock(); _open -= 1; lock.unlock()
        }
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        let deadline = Date().addingTimeInterval(2)
        while request.range(of: Data("\r\n\r\n".utf8)) == nil, request.count < 8192, Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 50) > 0 else { continue }
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { break }
            request.append(buffer, count: n)
        }
        lock.lock(); _requests.append(request); lock.unlock()
        handler(Client(fd: fd, request: request), self)
    }
}

/// Runs the real NWConnection path against a local server.
final class LiveSocketTests: XCTestCase {
    private let boundary = "arflebarfle"

    private func multipartPart(_ jpeg: Data) -> Data {
        Data("--\(boundary)\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8) + jpeg + Data("\r\n".utf8)
    }

    private func expectedRequest(port: Int) -> String {
        "GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUser-Agent: Python-urllib/3.12\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n"
    }

    private func stream(port: Int, errors: ErrorLog? = nil, stall: Duration = .seconds(5)) -> MJPEGStream {
        MJPEGStream(endpoint: RX5Endpoint(host: "127.0.0.1", livePort: port), backoff: [.milliseconds(50)],
                    transport: MJPEGStream.networkTransport(connectTimeout: .seconds(2), stallTimeout: stall),
                    onError: errors.map { log in { @Sendable error in log.add(error) } })
    }

    private func waitUntil(_ seconds: Double = 3, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testMultipartOverRealSocketSendsExactRequestAndClosesOnCancel() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        let server = try LocalSocketServer { client, server in
            // Headers and the first two frames in one write; then keep the socket open like the recorder.
            client.write(Data(("HTTP/1.1 200 OK\r\nServer: eCos/1.0\r\nConnection: close\r\n"
                + "Content-Type: multipart/x-mixed-replace;boundary=arflebarfle\r\n\r\n").utf8)
                + self.multipartPart(real) + self.multipartPart(real))
            Thread.sleep(forTimeInterval: 0.05)
            client.write(self.multipartPart(real))
            if client.waitForPeerClose(timeout: 10) { server.notePeerClosed() }
        }
        defer { server.stop() }
        let errors = ErrorLog()
        var frames: [Data] = []
        for await frame in stream(port: server.port, errors: errors).frames() {
            frames.append(frame)
            if frames.count == 3 { break }
        }
        XCTAssertEqual(frames, [real, real, real])
        try await waitUntil { server.peerClosedCount == 1 }
        XCTAssertEqual(server.peerClosedCount, 1, "stopping iteration must close the socket at once")
        // 6x the 50 ms backoff: a wrong reconnect after the stop would only show up after it.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.acceptCount, 1, "no reconnect after the consumer stopped")
        XCTAssertEqual(server.connectionCount, 1)
        XCTAssertEqual(server.maxSimultaneous, 1)
        XCTAssertEqual(String(decoding: server.requests[0], as: UTF8.self), expectedRequest(port: server.port))
        XCTAssertTrue(errors.all.isEmpty, "\(errors.all)")
    }

    func testCancellingTheConsumerTaskClosesTheSocket() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        let server = try LocalSocketServer { client, server in
            client.write(Data("HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace;boundary=arflebarfle\r\n\r\n".utf8)
                + self.multipartPart(real))
            if client.waitForPeerClose(timeout: 10) { server.notePeerClosed() }
        }
        defer { server.stop() }
        let gotFrame = expectation(description: "frame")
        let stream = stream(port: server.port)
        let consumer = Task {
            var fulfilled = false
            for await _ in stream.frames() where !fulfilled { fulfilled = true; gotFrame.fulfill() }
        }
        await fulfillment(of: [gotFrame], timeout: 5)
        XCTAssertEqual(server.peerClosedCount, 0, "connection stays open while the consumer runs")
        consumer.cancel()
        try await waitUntil { server.peerClosedCount == 1 }
        XCTAssertEqual(server.peerClosedCount, 1)
        try await Task.sleep(for: .milliseconds(300)) // 6x the 50 ms backoff
        XCTAssertEqual(server.acceptCount, 1, "no reconnect after cancellation")
        XCTAssertEqual(server.connectionCount, 1)
    }

    func testStillFallbackOverRealSocket() async throws {
        let real = try Fixture.data("mjpeg_now.jpg")
        let server = try LocalSocketServer { client, _ in
            client.write(Data("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nConnection: close\r\n\r\n".utf8) + real)
        }
        defer { server.stop() }
        let errors = ErrorLog()
        var frames: [Data] = []
        for await frame in stream(port: server.port, errors: errors).frames() {
            frames.append(frame)
            if frames.count == 2 { break }
        }
        XCTAssertEqual(frames, [real, real])
        XCTAssertTrue(errors.all.isEmpty, "\(errors.all)")
        XCTAssertEqual(server.connectionCount, 2)
        XCTAssertEqual(server.maxSimultaneous, 1)
        for request in server.requests {
            XCTAssertEqual(String(decoding: request, as: UTF8.self), expectedRequest(port: server.port))
        }
    }

    func testRedirectOverRealSocketIsAnErrorAndLocationIsNotFollowed() async throws {
        let decoy = try LocalSocketServer { client, _ in client.write("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n") }
        defer { decoy.stop() }
        let location = "http://127.0.0.1:\(decoy.port)/?custom=1&cmd=2001&par=0"
        let server = try LocalSocketServer { client, _ in
            client.write("HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\n\r\n")
        }
        defer { server.stop() }
        let errors = ErrorLog()
        let stream = stream(port: server.port, errors: errors)
        let consumer = Task { for await _ in stream.frames() {} }
        try await errors.wait(for: 2)
        consumer.cancel()
        XCTAssertEqual(errors.all.first as? RX5Error, .http(statusCode: 302))
        XCTAssertEqual(decoy.connectionCount, 0, "the Location must never be requested")
        XCTAssertGreaterThanOrEqual(server.connectionCount, 2)
        for request in server.requests {
            XCTAssertEqual(String(decoding: request, as: UTF8.self), expectedRequest(port: server.port))
        }
    }

    func testStallTimeoutReconnects() async throws {
        let server = try LocalSocketServer { client, _ in
            client.write("HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace;boundary=arflebarfle\r\n\r\n")
            _ = client.waitForPeerClose(timeout: 10) // send nothing more
        }
        defer { server.stop() }
        let errors = ErrorLog()
        let stream = stream(port: server.port, errors: errors, stall: .milliseconds(300))
        let consumer = Task { for await _ in stream.frames() {} }
        try await errors.wait(for: 2, seconds: 5)
        consumer.cancel()
        XCTAssertEqual(errors.all.first as? RX5Error, .timeout)
        XCTAssertGreaterThanOrEqual(server.connectionCount, 2, "reconnects after the stall")
        XCTAssertEqual(server.maxSimultaneous, 1, "the stalled connection is closed before the next one opens")
    }

    /// On macOS only 127.0.0.1 is configured on lo0, so a SYN to 127.0.0.2 is routed to lo0 and dropped
    /// unanswered: the "phone on the recorder's Wi-Fi, recorder silent" case, without any network.
    private static let blackhole = "127.0.0.2"

    /// True when a plain connect to `blackhole` is still unanswered after `seconds` (no RST, no connect).
    private static func blackholeDropsSYNs(seconds: Double = 0.3) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(9).bigEndian
        addr.sin_addr.s_addr = inet_addr(blackhole)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc != 0, errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        return poll(&pfd, 1, Int32(seconds * 1000)) == 0
    }

    func testConnectTimeoutFiresWhenTheHostNeverAnswers() async throws {
        try XCTSkipUnless(Self.blackholeDropsSYNs(), "\(Self.blackhole) answers on this machine; cannot simulate a silent recorder")
        let connection = NWLiveConnection(host: Self.blackhole, port: 8192, request: RX5Endpoint().liveStreamRequest,
                                          connectTimeout: .milliseconds(200), stallTimeout: .seconds(30))
        defer { connection.cancel() }
        let start = Date()
        do {
            let data = try await connection.read()
            XCTFail("expected RX5Error.timeout, got \(String(describing: data))")
        } catch {
            XCTAssertEqual(error as? RX5Error, .timeout, "\(error)")
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThanOrEqual(elapsed, 0.15, "fired before the connect timeout")
        XCTAssertLessThan(elapsed, 1.0, "connect timeout must fire close to its 200 ms deadline")
    }

    func testConnectionRefusedIsATransportError() async throws {
        // Grab a free port, then close it so nothing listens there.
        let probe = try LocalSocketServer { _, _ in }
        let port = probe.port
        probe.stop()
        let errors = ErrorLog()
        let stream = stream(port: port, errors: errors)
        let consumer = Task { for await _ in stream.frames() {} }
        try await errors.wait()
        consumer.cancel()
        XCTAssertEqual(errors.all.first as? RX5Error, .transport(.cannotConnectToHost))
    }
}
