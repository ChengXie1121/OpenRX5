import Foundation

struct RecordedRequest {
    let url: URL
    let method: String
    let headers: [String: String]

    var query: String { url.query ?? "" }
    var range: String? { headers["Range"] }
}

enum Reply {
    /// `failAfterBody` makes the connection drop after the body was delivered.
    case response(status: Int, headers: [String: String] = [:], body: Data = Data(), failAfterBody: Error? = nil)
    case failure(Error)
    /// Emitted through `wasRedirectedTo`, so the session consults its delegate (a plain 302 with a
    /// Location header would be delivered as-is without ever asking whether to follow it).
    case redirect(status: Int, location: String)
}

/// Stands in for the recorder: records every request and answers through `handler`.
final class StubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _handler: ((URLRequest) -> Reply)?
    private static var _requests: [RecordedRequest] = []
    private static var _inFlightFileRequests = 0
    private static var _maxInFlightFileRequests = 0

    static func install(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock(); defer { lock.unlock() }
        _handler = handler
        _requests = []
        _inFlightFileRequests = 0
        _maxInFlightFileRequests = 0
    }

    static var requests: [RecordedRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    static var maxInFlightFileRequests: Int { lock.lock(); defer { lock.unlock() }; return _maxInFlightFileRequests }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return config
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let url = request.url!
        let isFileRequest = url.path.hasPrefix("/Novatek/")
        Self.lock.lock()
        Self._requests.append(RecordedRequest(url: url, method: request.httpMethod ?? "GET", headers: request.allHTTPHeaderFields ?? [:]))
        let handler = Self._handler
        if isFileRequest {
            Self._inFlightFileRequests += 1
            Self._maxInFlightFileRequests = max(Self._maxInFlightFileRequests, Self._inFlightFileRequests)
        }
        Self.lock.unlock()

        let reply = handler?(request) ?? .failure(URLError(.cannotConnectToHost))
        let finish = {
            if isFileRequest {
                Self.lock.lock(); Self._inFlightFileRequests -= 1; Self.lock.unlock()
            }
        }
        switch reply {
        case .failure(let error):
            finish()
            client?.urlProtocol(self, didFailWithError: error)
        case .redirect(let status, let location):
            finish()
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Location": location])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: location)!), redirectResponse: response)
            // If the session declines to follow, the 3xx is the answer: finish it like a real body-less reply.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .response(let status, let headers, let givenBody, let failAfterBody):
            let body = Data(givenBody) // re-base slices so indices start at 0
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            var pos = 0
            while pos < body.count {
                let end = min(body.count, pos + 16 * 1024)
                client?.urlProtocol(self, didLoad: body[pos ..< end])
                pos = end
                // Slow enough that two unserialised downloads would overlap.
                if isFileRequest { Thread.sleep(forTimeInterval: 0.002) }
            }
            finish()
            if let failAfterBody { client?.urlProtocol(self, didFailWithError: failAfterBody) } else { client?.urlProtocolDidFinishLoading(self) }
        }
    }

    override func stopLoading() {}
}

/// A fake RX5: commands answer from the real fixtures, files from in-memory blobs.
struct FakeRX5 {
    var files: [String: Data] = [:] // keyed by URL path, e.g. /Novatek/Movie/x.TS
    var commandXML: [String: Data] = [:]

    static func withRealFixtures(files: [String: Data] = [:], listXML: Data? = nil) throws -> FakeRX5 {
        var fake = FakeRX5(files: files)
        for cmd in ["3016", "8005", "3012", "3037", "3014", "3017", "2016", "2009", "3024", "3019"] {
            fake.commandXML[cmd] = try Fixture.data("cmd_\(cmd).xml")
        }
        fake.commandXML["3015"] = try listXML ?? Fixture.data("cmd_3015_22files.xml")
        return fake
    }

    func reply(to request: URLRequest) -> Reply {
        let url = request.url!
        if url.path == "/" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let cmd = items.first(where: { $0.name == "cmd" })?.value, let xml = commandXML[cmd] else {
                return .response(status: 404)
            }
            return .response(status: 200, headers: ["Content-Type": "text/xml"], body: xml)
        }
        guard let blob = files[url.path] else { return .response(status: 404) }
        if request.httpMethod == "HEAD" {
            return .response(status: 200, headers: ["Content-Length": "\(blob.count)", "Accept-Ranges": "bytes"])
        }
        if let range = request.value(forHTTPHeaderField: "Range") {
            let spec = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            let start = Int(spec[0])!
            let end = spec[1].isEmpty ? blob.count - 1 : min(Int(spec[1])!, blob.count - 1)
            return .response(status: 206, headers: [
                "Content-Range": "bytes \(start)-\(end)/\(blob.count)",
                "Content-Length": "\(end - start + 1)",
            ], body: Data(blob[start ... end]))
        }
        return .response(status: 200, headers: ["Content-Length": "\(blob.count)"], body: blob)
    }

    func install() {
        StubURLProtocol.install { self.reply(to: $0) }
    }
}
