import Foundation

public enum ConnectionState: Equatable, Sendable {
    case connected
    case disconnected
}

/// Polls 3016 and publishes the connection state. Two consecutive failures mean disconnected;
/// polling continues afterwards so a recovered recorder is reported as connected again.
/// Only state changes are published. Single use: after `stop()` it cannot be restarted.
public final class Heartbeat: @unchecked Sendable {
    public static let defaultInterval: Duration = .seconds(5)
    public static let failureThreshold = 2

    private let beat: @Sendable () async throws -> Void
    private let interval: Duration
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var continuation: AsyncStream<ConnectionState>.Continuation?
    public let states: AsyncStream<ConnectionState>

    public convenience init(client: RX5Client, interval: Duration = Heartbeat.defaultInterval) {
        self.init(interval: interval) { try await client.heartbeat() }
    }

    init(interval: Duration, beat: @escaping @Sendable () async throws -> Void) {
        self.interval = interval
        self.beat = beat
        var captured: AsyncStream<ConnectionState>.Continuation!
        self.states = AsyncStream(bufferingPolicy: .bufferingNewest(8)) { captured = $0 }
        self.continuation = captured
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard task == nil, let continuation else { return } // single use: stop() finishes `states`
        let beat = beat, interval = interval
        task = Task {
            var failures = 0
            var published: ConnectionState?
            func publish(_ state: ConnectionState) {
                guard published != state else { return }
                published = state
                continuation.yield(state)
            }
            while !Task.isCancelled {
                do {
                    try await beat()
                    failures = 0
                    publish(.connected)
                } catch {
                    if Task.isCancelled { break }
                    failures += 1
                    if failures >= Heartbeat.failureThreshold { publish(.disconnected) }
                }
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        task?.cancel()
        task = nil
        continuation?.finish()
        continuation = nil
    }
}
