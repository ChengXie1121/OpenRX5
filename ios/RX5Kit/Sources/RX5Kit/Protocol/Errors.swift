import Foundation

public enum RX5Error: Error, Equatable {
    /// No response within the request timeout.
    case timeout
    /// Other connection-level failure (not on the recorder's WiFi, connection refused or lost, ...).
    case transport(URLError.Code)
    /// The host answered, but not like an RX5 (bad fingerprint or not the expected XML).
    case notRX5(String)
    /// Non-2xx HTTP status.
    case http(statusCode: Int)
    /// A well-formed HTTP answer whose body could not be parsed.
    case parse(String)
    /// The recorder answered with `Status != 0`.
    case commandFailed(command: Int, status: Int)
}

/// Why a FPATH was refused by `RX5Endpoint.fileURL(forFPATH:)`.
public enum FilePathError: Error, Equatable {
    case wrongPrefix
    case wrongExtension
    case parentTraversal
    case forbiddenCharacter(Character)
}

public enum TransferError: Error, Equatable {
    case notFound
    case badStatus(Int)
    /// HEAD `Content-Length` differs from the SIZE reported by 3015.
    case contentLengthMismatch(expected: Int64, actual: Int64)
    /// A 206 whose `Content-Range` total (or start) does not match, after the one allowed restart.
    case rangeMismatch(String)
    /// The body ended before SIZE bytes arrived without a transport error.
    case shortBody(expected: Int64, received: Int64)
    case moreThanExpected(expected: Int64)
}
