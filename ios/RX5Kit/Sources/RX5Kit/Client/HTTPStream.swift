import Foundation

/// Streams one HTTP response as chunks as they arrive (URLSession.bytes would hand out single
/// bytes, which delays live-view frames and is slow for 280 MB downloads).
enum HTTPEvent {
    case response(HTTPURLResponse)
    case data(Data)
}

extension URLSession {
    /// Cancelling the consuming task (or breaking out of the loop) cancels the request.
    func stream(_ request: URLRequest) -> AsyncThrowingStream<HTTPEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = dataTask(with: request)
            task.delegate = StreamDelegate(continuation: continuation)
            continuation.onTermination = { _ in task.cancel() }
            task.resume()
        }
    }
}

private final class StreamDelegate: NSObject, URLSessionDataDelegate {
    private let continuation: AsyncThrowingStream<HTTPEvent, Error>.Continuation

    init(continuation: AsyncThrowingStream<HTTPEvent, Error>.Continuation) {
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // read-only guarantee: never follow a Location the device chose
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            continuation.finish(throwing: URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        continuation.yield(.response(http))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
    }
}

func mapTransportError(_ error: Error) -> Error {
    guard let urlError = error as? URLError else { return error }
    if urlError.code == .cancelled { return CancellationError() }
    if urlError.code == .timedOut { return RX5Error.timeout }
    return RX5Error.transport(urlError.code)
}

func makeSession(_ configuration: URLSessionConfiguration, requestTimeout: TimeInterval, maxConnections: Int? = nil) -> URLSession {
    let config = configuration.copy() as! URLSessionConfiguration
    config.timeoutIntervalForRequest = requestTimeout
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.urlCache = nil
    config.waitsForConnectivity = false
    if let maxConnections { config.httpMaximumConnectionsPerHost = maxConnections }
    return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
}

/// Read-only guarantee: a 3xx from the device must never make the kit request another URL (a
/// `Location` such as `...TS?del=1` or `?cmd=2001&par=0` would be a write). The 3xx itself is
/// delivered as the response and every caller turns a non-2xx status into an error.
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
