import Foundation
import Network

/// One TCP connection for the live view. The reader pulls chunks one at a time (so a slow consumer
/// applies back-pressure instead of growing a buffer), and closes it with `cancel()`.
protocol LiveConnection: AnyObject, Sendable {
    /// The next chunk of bytes; `nil` once the server closed the connection cleanly.
    func read() async throws -> Data?
    /// Closes the connection now. Safe to call more than once and from any thread.
    func cancel()
}

/// Opens a connection to `host:port` and sends `request` once it is connected. Production uses
/// `MJPEGStream.networkTransport()`; tests inject a fake.
typealias LiveTransport = @Sendable (_ host: String, _ port: Int, _ request: Data) -> LiveConnection

extension MJPEGStream {
    /// No byte for this long while a read is waiting means the stream is stuck: drop it and reconnect.
    static let stallTimeout: Duration = .seconds(5)

    /// Raw TCP through Network.framework. 2026-11-16: URLSession got `image/jpeg` from :8192 while raw
    /// sockets on the same phone always got the multipart stream (fixtures/live_probe_2026-11-16), so the
    /// live view no longer goes through URLSession. That NWConnection gets the multipart answer on the
    /// real recorder is 未驗證 (it sends the same bytes as the probe; only a field run can confirm).
    static func networkTransport(connectTimeout: Duration = .seconds(RX5Client.commandTimeout),
                                 stallTimeout: Duration = MJPEGStream.stallTimeout) -> LiveTransport {
        { host, port, request in
            NWLiveConnection(host: host, port: port, request: request,
                             connectTimeout: connectTimeout, stallTimeout: stallTimeout)
        }
    }
}

/// `LiveConnection` over `NWConnection`. All mutable state is confined to `queue`.
final class NWLiveConnection: LiveConnection, @unchecked Sendable {
    private enum Phase {
        case connecting
        case ready
        case done(Error?)
    }

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "RX5Kit.live-connection")
    private let timer: DispatchSourceTimer
    private let request: Data
    private let stallTimeout: TimeInterval

    // queue-confined
    private var phase = Phase.connecting
    private var pending: CheckedContinuation<Data?, Error>?

    init(host: String, port: Int, request: Data, connectTimeout: Duration, stallTimeout: Duration) {
        self.request = request
        self.stallTimeout = stallTimeout.timeInterval
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.preferNoProxies = true
        connection = NWConnection(host: NWEndpoint.Host(host),
                                  port: NWEndpoint.Port(rawValue: UInt16(port)) ?? .any,
                                  using: parameters)
        timer = DispatchSource.makeTimerSource(queue: queue)
        // One timer: the connect timeout until `.ready`, then the stall timeout while a read waits.
        timer.setEventHandler { [weak self] in self?.fail(RX5Error.timeout) }
        timer.schedule(deadline: .now() + connectTimeout.timeInterval)
        timer.resume()
        connection.stateUpdateHandler = { [weak self] state in self?.handle(state) }
        connection.start(queue: queue)
    }

    deinit {
        timer.cancel()
        connection.cancel()
    }

    func read() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                queue.async { self.enqueue(continuation) }
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        connection.cancel() // thread-safe; closes the socket without waiting for the queue
        queue.async { self.fail(CancellationError()) }
    }

    // MARK: queue

    private func enqueue(_ continuation: CheckedContinuation<Data?, Error>) {
        precondition(pending == nil, "one reader at a time")
        switch phase {
        case .done(let error):
            if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: nil) }
        case .connecting:
            pending = continuation // received once the connection is ready
        case .ready:
            pending = continuation
            receive()
        }
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard case .connecting = phase else { return }
            phase = .ready
            timer.schedule(deadline: .distantFuture)
            connection.send(content: request, completion: .contentProcessed { [weak self] error in
                if let error { self?.fail(Self.map(error)) }
            })
            if pending != nil { receive() }
        case .waiting(let error):
            // NWConnection would keep retrying (e.g. connection refused). Fail instead and let
            // MJPEGStream's backoff decide when to try again.
            fail(Self.map(error))
        case .failed(let error):
            fail(Self.map(error))
        case .cancelled:
            fail(CancellationError())
        default:
            break
        }
    }

    private func receive() {
        timer.schedule(deadline: .now() + stallTimeout)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, case .ready = self.phase else { return }
            self.timer.schedule(deadline: .distantFuture)
            if let data, !data.isEmpty {
                let continuation = self.pending
                self.pending = nil
                // Deliver the bytes first; the next read reports the end or the error.
                if let error { self.finish(Self.map(error)) } else if isComplete { self.finish(nil) }
                continuation?.resume(returning: data)
            } else if let error {
                self.fail(Self.map(error))
            } else if isComplete {
                self.finish(nil)
            } else {
                self.receive()
            }
        }
    }

    private func fail(_ error: Error) {
        if case .done = phase { return }
        finish(error)
    }

    private func finish(_ error: Error?) {
        if case .done = phase { return }
        phase = .done(error)
        timer.cancel()
        connection.cancel()
        if let continuation = pending {
            pending = nil
            if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: nil) }
        }
    }

    /// Maps Network.framework errors onto the cases the app already explains.
    static func map(_ error: NWError) -> Error {
        switch error {
        case .posix(let code):
            switch code {
            case .ECANCELED: return CancellationError()
            case .ETIMEDOUT: return RX5Error.timeout
            case .ECONNREFUSED: return RX5Error.transport(.cannotConnectToHost)
            case .ENETUNREACH, .ENETDOWN, .EHOSTUNREACH, .EHOSTDOWN: return RX5Error.transport(.notConnectedToInternet)
            case .ECONNRESET, .ECONNABORTED, .EPIPE, .ENOTCONN: return RX5Error.transport(.networkConnectionLost)
            default: return RX5Error.transport(.unknown)
            }
        case .dns(let code):
            // kDNSServiceErr_PolicyDenied (-65570): iOS reports a denied Local Network permission this
            // way; mapped so the app shows its permission hint. 未驗證 on a real iPhone.
            return code == -65570 ? RX5Error.transport(.notConnectedToInternet) : RX5Error.transport(.cannotFindHost)
        default:
            return RX5Error.transport(.unknown)
        }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let c = components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18
    }
}
