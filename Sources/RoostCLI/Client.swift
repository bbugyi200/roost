import Foundation
import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

public enum CLIClientError: Error, Equatable, Sendable {
    case notRunning
    case emptyResponse
    case transport(String)
}

public protocol DaemonClient: Sendable {
    func send(_ request: Request) throws -> Response
    func subscribe(_ request: Request) throws -> [Response]
    func stream(_ request: Request, onResponse: @escaping @Sendable (Response) -> Bool) throws
}

public struct SocketDaemonClient: DaemonClient {
    public var path: String
    public var client: UnixSocketClient

    public init(path: String, client: UnixSocketClient = UnixSocketClient()) {
        self.path = path
        self.client = client
    }

    public func send(_ request: Request) throws -> Response {
        guard let response = try exchange(request).first else { throw CLIClientError.emptyResponse }
        return response
    }

    public func subscribe(_ request: Request) throws -> [Response] {
        try exchange(request)
    }

    public func stream(
        _ request: Request, onResponse: @escaping @Sendable (Response) -> Bool
    ) throws {
        do {
            try client.stream(request, at: path, onResponse: onResponse)
        } catch let error as UnixSocketError {
            if isMissing(error) { throw CLIClientError.notRunning }
            throw CLIClientError.transport(error.description)
        }
    }

    private func exchange(_ request: Request) throws -> [Response] {
        do {
            return try client.exchange(request, at: path)
        } catch let error as UnixSocketError {
            if isMissing(error) { throw CLIClientError.notRunning }
            throw CLIClientError.transport(error.description)
        }
    }

    private func isMissing(_ error: UnixSocketError) -> Bool {
        switch error {
        case .connectionTimedOut, .invalidPath:
            true
        case .streamTimedOut:
            false
        case .system(_, let code):
            [ENOENT, ECONNREFUSED, ECONNRESET, ENOTSOCK, ETIMEDOUT, EHOSTUNREACH].contains(code)
        }
    }
}

public enum Origin {
    public static func wireValue(environment: [String: String]) -> String {
        guard let connection = environment["SSH_CONNECTION"], !connection.isEmpty else {
            return "cli"
        }
        let ip = connection.split(separator: " ").first.map(String.init) ?? ""
        return "ssh{\(ip)}"
    }
}

enum JSONOutput {
    static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        var text = String(decoding: data, as: UTF8.self)
        if !text.hasSuffix("\n") { text.append("\n") }
        return text
    }
}

struct LogJSON: Encodable {
    var schemaVersion = 1
    var sessions: [SessionLogEntry]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case sessions
    }
}
