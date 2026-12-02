import Foundation

public enum MJPEGError: Error, Equatable {
    case badResponse(String)
    case notJPEG
}

/// Incremental parser for `multipart/x-mixed-replace` as sent by the recorder on port 8192
/// (`boundary=arflebarfle`, one JPEG per part).
public struct MJPEGParser {
    private enum State {
        case seekingBoundary
        case readingHeaders
        case readingBody(length: Int?)
        case finished
    }

    private let delimiter: Data
    private var buffer = Data()
    private var state = State.seekingBoundary

    public init(boundary: String) {
        delimiter = Data("--\(boundary)".utf8)
    }

    /// `multipart/x-mixed-replace;boundary=arflebarfle` gives `arflebarfle`.
    public static func boundary(fromContentType contentType: String) -> String? {
        let parts = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.first?.lowercased() == "multipart/x-mixed-replace" else { return nil }
        for part in parts.dropFirst() where part.lowercased().hasPrefix("boundary=") {
            let value = part.dropFirst("boundary=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// Returns every JPEG completed by `data`.
    public mutating func feed(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var frames: [Data] = []
        while true {
            switch state {
            case .finished:
                buffer.removeAll()
                return frames

            case .seekingBoundary:
                guard let range = buffer.range(of: delimiter) else {
                    // Keep a tail that could be the start of the delimiter.
                    if buffer.count >= delimiter.count { buffer = Data(buffer.suffix(delimiter.count - 1)) }
                    return frames
                }
                buffer = Data(buffer[range.upperBound...])
                state = .readingHeaders

            case .readingHeaders:
                if buffer.starts(with: Data("--".utf8)) { state = .finished; continue } // closing delimiter
                guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if buffer.count > 4096 { throw MJPEGError.badResponse("part headers too long") }
                    return frames
                }
                let headers = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                buffer = Data(buffer[end.upperBound...])
                let length = Self.contentLength(in: headers)
                // A negative length would trap in `prefix`; raw socket bytes reach here unvalidated.
                if let length, length < 0 { throw MJPEGError.badResponse("bad part Content-Length") }
                state = .readingBody(length: length)

            case .readingBody(let length):
                let body: Data
                if let length {
                    guard buffer.count >= length else { return frames }
                    body = Data(buffer.prefix(length))
                    buffer = Data(buffer.dropFirst(length))
                } else {
                    guard let next = buffer.range(of: Data("\r\n".utf8 + delimiter)) ?? buffer.range(of: delimiter) else {
                        return frames
                    }
                    body = Data(buffer[..<next.lowerBound])
                    buffer = Data(buffer[next.lowerBound...])
                }
                guard body.starts(with: [0xFF, 0xD8]) else { throw MJPEGError.notJPEG }
                frames.append(body)
                state = .seekingBoundary
            }
        }
    }

    private static func contentLength(in headers: String) -> Int? {
        for line in headers.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0].lowercased() == "content-length" { return Int(pair[1]) }
        }
        return nil
    }
}

/// Live view from `http://<host>:8192`. Reconnects with backoff when the connection drops or fails:
/// the recorder refuses a client that reconnects immediately after a disconnect.
///
/// Read-only: the only bytes ever sent are `RX5Endpoint.liveStreamRequest` (one GET for `/`). The
/// response is parsed here; any status other than 200 is an error and a `Location` is never followed.
/// There is exactly one connection per stream at a time: a second one while the first is open gets an
/// empty answer from the recorder (fixtures/live_probe_2026-11-16/round2_log.txt, case B).
public final class MJPEGStream: Sendable {
    public static let defaultBackoff: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]

    private let endpoint: RX5Endpoint
    private let transport: LiveTransport
    private let backoff: [Duration]
    private let onError: (@Sendable (Error) -> Void)?

    /// - Parameter onError: called for every failed or ended connection before the backoff wait.
    public convenience init(endpoint: RX5Endpoint = RX5Endpoint(), backoff: [Duration] = MJPEGStream.defaultBackoff,
                            onError: (@Sendable (Error) -> Void)? = nil) {
        self.init(endpoint: endpoint, backoff: backoff, transport: MJPEGStream.networkTransport(), onError: onError)
    }

    init(endpoint: RX5Endpoint, backoff: [Duration], transport: @escaping LiveTransport,
         onError: (@Sendable (Error) -> Void)?) {
        precondition(!backoff.isEmpty)
        self.endpoint = endpoint
        self.transport = transport
        self.backoff = backoff
        self.onError = onError
    }

    /// JPEG frames. Stops (and closes the connection) when the consumer stops iterating or its task is cancelled.
    /// Only the newest frames are buffered, so a slow consumer drops old frames.
    public func frames() -> AsyncStream<Data> {
        AsyncStream(bufferingPolicy: .bufferingNewest(2)) { continuation in
            let task = Task {
                var attempt = 0
                while !Task.isCancelled {
                    do {
                        let outcome = try await self.readFrames { frame in
                            attempt = 0
                            continuation.yield(frame)
                        }
                        if outcome == .snapshot {
                            // One still per connection: ask again shortly instead of reporting an error.
                            try? await Task.sleep(for: MJPEGStream.snapshotInterval)
                            continue
                        }
                        self.onError?(MJPEGError.badResponse("stream ended"))
                    } catch {
                        if Task.isCancelled { break }
                        self.onError?(error)
                    }
                    let delay = self.backoff[min(attempt, self.backoff.count - 1)]
                    attempt += 1
                    try? await Task.sleep(for: delay)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    enum Outcome { case streamEnded, snapshot }

    static let snapshotInterval: Duration = .milliseconds(500)
    static let maxStillBytes = 2 * 1024 * 1024
    static let maxResponseHeaderBytes = 8 * 1024

    /// One connection, closed before this returns (or throws, or the task is cancelled).
    private func readFrames(_ emit: (Data) -> Void) async throws -> Outcome {
        let connection = transport(endpoint.host, endpoint.livePort, endpoint.liveStreamRequest)
        defer { connection.cancel() }
        return try await withTaskCancellationHandler {
            try await Self.readResponse(from: connection, emit: emit)
        } onCancel: {
            connection.cancel()
        }
    }

    static func readResponse(from connection: LiveConnection, emit: (Data) -> Void) async throws -> Outcome {
        let separator = Data("\r\n\r\n".utf8)
        var buffer = Data()
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            guard let chunk = try await connection.read() else {
                // An empty answer is what a second, concurrent connection gets (round2_log.txt case B).
                throw MJPEGError.badResponse(buffer.isEmpty ? "empty response" : "connection closed inside the response headers")
            }
            let searchFrom = buffer.count >= 3 ? buffer.count - 3 : 0
            buffer.append(chunk)
            headerEnd = buffer[(buffer.startIndex + searchFrom)...].range(of: separator)
            if let end = headerEnd, end.lowerBound - buffer.startIndex > maxResponseHeaderBytes { headerEnd = nil }
            if headerEnd == nil, buffer.count > maxResponseHeaderBytes {
                throw MJPEGError.badResponse("response headers too long")
            }
        }
        let head = try HTTPResponseHead(buffer[..<headerEnd!.lowerBound])
        // Read-only guarantee: a 3xx is an error like any other non-200; its Location is never read.
        guard head.status == 200 else { throw RX5Error.http(statusCode: head.status) }
        if let encoding = head.headers["transfer-encoding"], encoding.lowercased() != "identity" {
            // The recorder was not seen to use chunked encoding (未驗證 for every firmware); refusing it
            // is safer than feeding chunk-size lines into the JPEG parser.
            throw MJPEGError.badResponse("unsupported Transfer-Encoding \(encoding)")
        }
        let type = head.headers["content-type"] ?? ""
        // Body bytes that arrived together with the headers.
        let body = Data(buffer[headerEnd!.upperBound...])

        if type.lowercased().hasPrefix("image/jpeg") {
            // Fallback: a single still per request (what URLSession was given in the field).
            var contentLength: Int?
            if let value = head.headers["content-length"] {
                // Negative or non-numeric: refuse it (a negative length would trap in `prefix`).
                guard let n = Int(value), n >= 0 else { throw MJPEGError.badResponse("bad Content-Length") }
                contentLength = n
            }
            try await emit(readStill(from: connection, first: body, contentLength: contentLength))
            return .snapshot
        }
        guard let boundary = MJPEGParser.boundary(fromContentType: type) else {
            throw MJPEGError.badResponse("unexpected Content-Type \(type)")
        }
        var parser = MJPEGParser(boundary: boundary)
        var chunk: Data? = body
        while let data = chunk {
            if !data.isEmpty {
                for frame in try parser.feed(data) { emit(frame) }
            }
            chunk = try await connection.read()
        }
        return .streamEnded
    }

    private static func readStill(from connection: LiveConnection, first: Data, contentLength: Int?) async throws -> Data {
        if let contentLength, contentLength < 0 { throw MJPEGError.badResponse("bad Content-Length") }
        if let contentLength, contentLength > maxStillBytes { throw MJPEGError.badResponse("still image too large") }
        var still = first
        while true {
            if let contentLength, still.count >= contentLength {
                still = Data(still.prefix(contentLength))
                break
            }
            if still.count > maxStillBytes { throw MJPEGError.badResponse("still image too large") }
            guard let chunk = try await connection.read() else { break }
            still.append(chunk)
        }
        if let contentLength, still.count < contentLength { throw MJPEGError.badResponse("still image truncated") }
        guard still.starts(with: [0xFF, 0xD8]) else { throw MJPEGError.badResponse("still is not a JPEG") }
        return still
    }
}

/// Status line and headers of an HTTP/1.x response (header names lower-cased).
struct HTTPResponseHead {
    let status: Int
    let headers: [String: String]

    init(_ data: Data) throws {
        // ISO Latin-1 maps every byte, so odd bytes in a header cannot make decoding fail.
        let text = String(data: Data(data), encoding: .isoLatin1) ?? ""
        var lines = text.components(separatedBy: "\r\n")
        let statusLine = lines.isEmpty ? "" : lines.removeFirst()
        let parts = statusLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/1."), parts[1].count == 3, let status = Int(parts[1]) else {
            throw MJPEGError.badResponse("bad status line \(statusLine.prefix(64))")
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers[name] == nil { headers[name] = value }
        }
        self.status = status
        self.headers = headers
    }
}
