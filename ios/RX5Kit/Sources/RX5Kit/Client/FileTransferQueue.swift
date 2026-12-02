import Foundation

/// All requests to the recorder's file server (thumbnail range fetches and downloads) go through
/// this actor, one at a time: two simultaneous downloads make one of them receive only 128 bytes
/// (PROTOCOL.md 0.1). Waiting callers run in FIFO order. `cmd=` requests do not use this queue.
public actor FileTransferQueue {
    public static let thumbnailHeadSize = 256 * 1024
    private static let idleTimeout: TimeInterval = 20

    public let endpoint: RX5Endpoint
    private let session: URLSession
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(endpoint: RX5Endpoint = RX5Endpoint(), configuration: URLSessionConfiguration = .ephemeral) {
        self.endpoint = endpoint
        self.session = makeSession(configuration, requestTimeout: Self.idleTimeout, maxConnections: 1)
    }

    // MARK: serialisation

    private func acquire() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    private func exclusive<T>(_ operation: () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    // MARK: thumbnail head

    /// First `byteCount` bytes of a recording, for `TSThumbnailer`. Fails unless the server answers
    /// 206 with a `Content-Range` total equal to the listed size (which also rejects the file that is
    /// still being recorded, whose reported length is a pre-allocated placeholder).
    public func fetchHead(of file: RecordingFile, byteCount: Int = FileTransferQueue.thumbnailHeadSize) async throws -> Data {
        let url = try endpoint.fileURL(forFPATH: file.fpath)
        let wanted = Int(min(Int64(byteCount), file.size))
        return try await exclusive {
            var request = URLRequest(url: url)
            request.setValue("bytes=0-\(wanted - 1)", forHTTPHeaderField: "Range")
            var data = Data()
            var sawResponse = false
            do {
                for try await event in session.stream(request) {
                    switch event {
                    case .response(let http):
                        sawResponse = true
                        try Self.requireStatus(http, expecting: 206)
                        try Self.requireRange(http, start: 0, total: file.size)
                    case .data(let chunk):
                        data.append(chunk)
                    }
                    if data.count >= wanted { break }
                }
            } catch {
                throw mapTransportError(error)
            }
            try Task.checkCancellation()
            guard sawResponse, data.count >= wanted else {
                throw TransferError.shortBody(expected: Int64(wanted), received: Int64(data.count))
            }
            return data.prefix(wanted)
        }
    }

    // MARK: download

    /// Downloads `file` to `destination`. Data goes to `destination.part` first and is moved into
    /// place only after the received size equals the listed SIZE and the HEAD Content-Length.
    ///
    /// A `.part` file left by a transport error or cancellation is resumed with a Range request on the
    /// next call. Every other failure (404, wrong status, size or Content-Range mismatch, short
    /// body) deletes it. `destination` itself is never created on failure.
    public func download(_ file: RecordingFile, to destination: URL,
                         progress: (@Sendable (_ received: Int64, _ total: Int64) -> Void)? = nil) async throws {
        let url = try endpoint.fileURL(forFPATH: file.fpath)
        let partURL = destination.appendingPathExtension("part")
        try await exclusive {
            do {
                try await performDownload(file: file, url: url, partURL: partURL, destination: destination, progress: progress)
            } catch let error as TransferError {
                try? FileManager.default.removeItem(at: partURL)
                throw error
            } catch {
                // Transport error or cancellation: keep the partial file for resuming.
                throw mapTransportError(error)
            }
        }
    }

    private func performDownload(file: RecordingFile, url: URL, partURL: URL, destination: URL,
                                 progress: (@Sendable (Int64, Int64) -> Void)?) async throws {
        let fm = FileManager.default
        try await verifyHead(url: url, expectedSize: file.size)

        var restartAllowed = true
        attempts: while true {
            var offset = Self.size(of: partURL)
            if offset > file.size {
                try fm.removeItem(at: partURL)
                offset = 0
            }
            if offset == 0 { fm.createFile(atPath: partURL.path, contents: nil) }

            if offset < file.size {
                var request = URLRequest(url: url)
                if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
                let handle = try FileHandle(forWritingTo: partURL)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                var received = offset
                var sawResponse = false

                for try await event in session.stream(request) {
                    switch event {
                    case .response(let http):
                        sawResponse = true
                        switch http.statusCode {
                        case 206:
                            do { try Self.requireRange(http, start: offset, total: file.size) } catch let TransferError.rangeMismatch(reason) {
                                guard restartAllowed else { throw TransferError.rangeMismatch(reason) }
                                restartAllowed = false
                                try? handle.close()
                                try fm.removeItem(at: partURL)
                                continue attempts
                            }
                        case 200:
                            guard http.expectedContentLength == file.size || http.expectedContentLength == -1 else {
                                throw TransferError.contentLengthMismatch(expected: file.size, actual: http.expectedContentLength)
                            }
                            if offset > 0 {
                                // The server ignored the Range header and sends the whole file.
                                try handle.truncate(atOffset: 0)
                                try handle.seek(toOffset: 0)
                                received = 0
                            }
                        case 404: throw TransferError.notFound
                        default: throw TransferError.badStatus(http.statusCode)
                        }
                    case .data(let chunk):
                        received += Int64(chunk.count)
                        guard received <= file.size else { throw TransferError.moreThanExpected(expected: file.size) }
                        try handle.write(contentsOf: chunk)
                        progress?(received, file.size)
                    }
                }
                // A cancelled task ends the stream normally; that must not look like a short body.
                try Task.checkCancellation()
                guard sawResponse else { throw URLError(.badServerResponse) }
                guard received == file.size else {
                    throw TransferError.shortBody(expected: file.size, received: received)
                }
            }
            break
        }

        guard Self.size(of: partURL) == file.size else {
            throw TransferError.shortBody(expected: file.size, received: Self.size(of: partURL))
        }
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: partURL, to: destination)
        progress?(file.size, file.size)
    }

    private func verifyHead(url: URL, expectedSize: Int64) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        let response: URLResponse
        (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        try Self.requireStatus(http, expecting: 200)
        let length = http.expectedContentLength
        guard length == expectedSize else {
            throw TransferError.contentLengthMismatch(expected: expectedSize, actual: length)
        }
    }

    // MARK: response checks

    private static func requireStatus(_ http: HTTPURLResponse, expecting expected: Int) throws {
        switch http.statusCode {
        case expected: return
        case 404: throw TransferError.notFound
        default: throw TransferError.badStatus(http.statusCode)
        }
    }

    /// `Content-Range: bytes <start>-<end>/<total>`
    private static func requireRange(_ http: HTTPURLResponse, start: Int64, total: Int64) throws {
        guard let header = http.value(forHTTPHeaderField: "Content-Range") else {
            throw TransferError.rangeMismatch("missing Content-Range")
        }
        let parts = header.split(whereSeparator: { " -/".contains($0) })
        guard parts.count == 4, parts[0] == "bytes", let first = Int64(parts[1]), let reportedTotal = Int64(parts[3]) else {
            throw TransferError.rangeMismatch("unparseable Content-Range \(header)")
        }
        guard reportedTotal == total else {
            throw TransferError.rangeMismatch("total \(reportedTotal), expected \(total)")
        }
        guard first == start else {
            throw TransferError.rangeMismatch("starts at \(first), expected \(start)")
        }
    }

    private static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }
}
