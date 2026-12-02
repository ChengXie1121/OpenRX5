import Foundation
@testable import RX5Kit

/// Stands in for the recorder's :8192 socket: answers every connection from a script and records
/// what was opened, which connections were cancelled and how many were open at once.
final class FakeLiveTransport: @unchecked Sendable {
    enum Script {
        /// Hands out `chunks` in order, then ends cleanly (or throws `end`).
        case bytes([Data], end: Error? = nil)
        /// Hands out `chunks`, then keeps the connection open until it is cancelled.
        case bytesThenHold([Data])
        /// The first read fails.
        case failure(Error)
    }

    struct Opened {
        let host: String
        let port: Int
        let request: Data
        let connection: FakeLiveConnection
    }

    private let lock = NSLock()
    private let script: (Int) -> Script
    private var _opened: [Opened] = []
    private var _open = 0
    private var _maxOpen = 0

    /// `script` gets the 1-based connection number.
    init(_ script: @escaping (Int) -> Script) {
        self.script = script
    }

    var opened: [Opened] { lock.lock(); defer { lock.unlock() }; return _opened }
    var maxSimultaneous: Int { lock.lock(); defer { lock.unlock() }; return _maxOpen }

    var transport: LiveTransport {
        { [self] host, port, request in
            lock.lock()
            let number = _opened.count + 1
            lock.unlock()
            let connection = FakeLiveConnection(script(number)) { [self] in
                lock.lock(); _open -= 1; lock.unlock()
            }
            lock.lock()
            _opened.append(Opened(host: host, port: port, request: request, connection: connection))
            _open += 1
            _maxOpen = max(_maxOpen, _open)
            lock.unlock()
            return connection
        }
    }

    static func response(_ status: String = "200 OK", headers: [String], body: Data = Data()) -> Data {
        var d = Data(("HTTP/1.1 \(status)\r\n" + headers.map { $0 + "\r\n" }.joined() + "\r\n").utf8)
        d.append(body)
        return d
    }
}

final class FakeLiveConnection: LiveConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [Data]
    private let end: Error?
    private let hold: Bool
    private var failure: Error?
    private var _cancelled = false
    private var closed = false
    private var waiter: CheckedContinuation<Data?, Error>?
    private let onClose: () -> Void

    init(_ script: FakeLiveTransport.Script, onClose: @escaping () -> Void) {
        self.onClose = onClose
        switch script {
        case .bytes(let c, let e): chunks = c; end = e; hold = false
        case .bytesThenHold(let c): chunks = c; end = nil; hold = true
        case .failure(let e): chunks = []; end = nil; hold = false; failure = e
        }
    }

    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    func read() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                lock.lock()
                if _cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                if let failure { self.failure = nil; lock.unlock(); close(); continuation.resume(throwing: failure); return }
                if !chunks.isEmpty { let c = chunks.removeFirst(); lock.unlock(); continuation.resume(returning: c); return }
                if hold { waiter = continuation; lock.unlock(); return }
                lock.unlock()
                close()
                if let end { continuation.resume(throwing: end) } else { continuation.resume(returning: nil) }
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        lock.lock()
        _cancelled = true
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        close()
        waiter?.resume(throwing: CancellationError())
    }

    private func close() {
        lock.lock()
        let first = !closed
        closed = true
        lock.unlock()
        if first { onClose() }
    }
}

final class ErrorLog: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [Error] = []
    func add(_ e: Error) { lock.lock(); errors.append(e); lock.unlock() }
    var all: [Error] { lock.lock(); defer { lock.unlock() }; return errors }

    /// Polls until at least `count` errors arrived (or `seconds` passed).
    func wait(for count: Int = 1, seconds: Double = 3) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while all.count < count, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    }
}
