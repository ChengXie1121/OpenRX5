import Foundation

/// Builds every URL RX5Kit is allowed to request. Nothing else in the package creates a URL for
/// the recorder, so the guarantees are enforced here: reads never carry `par` / `str`, and the only
/// URL with `par` comes from the closed `WriteCommand` enum.
public struct RX5Endpoint: Sendable, Equatable {
    public static let defaultHost = "192.168.1.254"
    public static let liveStreamPort = 8192

    public let host: String
    /// Always `liveStreamPort` in production; only tests pick another port (a local server on 127.0.0.1).
    let livePort: Int

    public init(host: String = RX5Endpoint.defaultHost) {
        self.init(host: host, livePort: Self.liveStreamPort)
    }

    /// Test seam: same host validation, live view on `livePort` instead of 8192.
    init(host: String, livePort: Int) {
        precondition(!host.isEmpty && host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") },
                     "host must be a bare IP or hostname")
        precondition((1...65535).contains(livePort))
        self.host = host
        self.livePort = livePort
    }

    /// `http://<host>/?custom=1&cmd=<n>`, never with `par` or `str`.
    public func commandURL(_ command: ReadCommand) -> URL {
        var c = URLComponents()
        c.scheme = "http"
        c.host = host
        c.path = "/"
        c.queryItems = [URLQueryItem(name: "custom", value: "1"), URLQueryItem(name: "cmd", value: command.rawValue)]
        return c.url!
    }

    /// `http://<host>/?custom=1&cmd=<n>&par=<v>` for the closed set of approved writes.
    public func commandURL(_ command: WriteCommand) -> URL {
        var c = URLComponents()
        c.scheme = "http"
        c.host = host
        c.path = "/"
        c.queryItems = [URLQueryItem(name: "custom", value: "1"),
                        URLQueryItem(name: "cmd", value: String(command.number)),
                        URLQueryItem(name: "par", value: String(command.parameter))]
        return c.url!
    }

    /// Fixed MJPEG address. Command 2019 (which reports it) is a write-class command and is not sent.
    public var liveStreamURL: URL {
        var c = URLComponents()
        c.scheme = "http"
        c.host = host
        c.port = livePort
        return c.url!
    }

    /// The only bytes the live view ever sends: one GET for `/` on the live port. The host is validated
    /// above (ASCII letters, digits, `.` and `-`), so it cannot inject a CR/LF or another header.
    ///
    /// Field evidence from the iPhone (fixtures/live_probe_2026-11-16), where URLSession got a single
    /// `image/jpeg` but every other client got `multipart/x-mixed-replace;boundary=arflebarfle`:
    /// - round1_log.txt `python_default`: Python urllib with this header set (Host, `Accept-Encoding:
    ///   identity`, `User-Agent: Python-urllib/3.12`, `Connection: close`), in urllib's own header order;
    /// - round2_log.txt `A0 raw + close`: this exact framing over a raw socket (request line, Host,
    ///   headers, `Connection`, blank line), but with the iPhone's CFNetwork headers.
    /// These exact bytes in this header order were not themselves sent in the field: 未驗證. Both runs
    /// above succeeded with different header sets, so the header order is not expected to matter.
    var liveStreamRequest: Data {
        let lines: [String] = [
            "GET / HTTP/1.1",
            "Host: \(host):\(livePort)",
            "User-Agent: Python-urllib/3.12",
            "Accept-Encoding: identity",
            "Connection: close",
            "",
            "",
        ]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    /// Download URL for a recording, derived only from a FPATH reported by 3015
    /// (`A:\Novatek\Movie\x.TS` becomes `http://<host>/Novatek/Movie/x.TS`). The result never has a query.
    public func fileURL(forFPATH fpath: String) throws -> URL {
        let prefix = "A:\\Novatek\\"
        guard fpath.hasPrefix(prefix) else { throw FilePathError.wrongPrefix }
        guard !fpath.contains("..") else { throw FilePathError.parentTraversal }
        if let bad = fpath.first(where: { "?#%".contains($0) }) { throw FilePathError.forbiddenCharacter(bad) }
        guard fpath.lowercased().hasSuffix(".ts") else { throw FilePathError.wrongExtension }

        let relative = fpath.dropFirst(2) // strip "A:"
        let path = relative.replacingOccurrences(of: "\\", with: "/")
        // Anything outside this set could smuggle in encoding, spaces or control characters.
        if let bad = path.first(where: { !($0.isASCII && ($0.isLetter || $0.isNumber || "/_.-".contains($0))) }) {
            throw FilePathError.forbiddenCharacter(bad)
        }
        var c = URLComponents()
        c.scheme = "http"
        c.host = host
        c.path = path
        return c.url!
    }
}
