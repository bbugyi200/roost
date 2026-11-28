import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc

    private struct LinuxPeerCredential {
        var processID: pid_t = 0
        var userID: uid_t = 0
        var groupID: gid_t = 0
    }
#endif

public struct PeerCredentials: Equatable, Sendable {
    public var userID: UInt32
    public var groupID: UInt32

    public init(userID: UInt32, groupID: UInt32) {
        self.userID = userID
        self.groupID = groupID
    }
}

public enum UnixSocketError: Error, CustomStringConvertible {
    case system(operation: String, code: Int32)
    case invalidPath(String)
    case connectionTimedOut
    case streamTimedOut

    public var description: String {
        switch self {
        case .system(let operation, let code):
            "\(operation) failed: \(String(cString: strerror(code)))"
        case .invalidPath(let path): "Invalid Unix socket path: \(path)"
        case .connectionTimedOut: "Unix socket connection timed out."
        case .streamTimedOut: "Unix socket stream timed out."
        }
    }
}

public enum UnixSocket {
    public static func peerCredentials(fileDescriptor: Int32) throws -> PeerCredentials {
        #if canImport(Darwin)
            var uid = uid_t()
            var gid = gid_t()
            guard getpeereid(fileDescriptor, &uid, &gid) == 0 else {
                throw UnixSocketError.system(operation: "getpeereid", code: errno)
            }
            return PeerCredentials(userID: UInt32(uid), groupID: UInt32(gid))
        #elseif canImport(Glibc)
            var credentials = LinuxPeerCredential()
            var length = socklen_t(MemoryLayout<LinuxPeerCredential>.size)
            let result = withUnsafeMutablePointer(to: &credentials) { pointer in
                getsockopt(
                    fileDescriptor,
                    SOL_SOCKET,
                    SO_PEERCRED,
                    pointer,
                    &length
                )
            }
            guard result == 0 else {
                throw UnixSocketError.system(operation: "getsockopt(SO_PEERCRED)", code: errno)
            }
            return PeerCredentials(
                userID: UInt32(credentials.userID), groupID: UInt32(credentials.groupID))
        #else
            throw UnixSocketError.system(operation: "peer credentials", code: ENOTSUP)
        #endif
    }

    fileprivate static func makeAddress(path: String) throws -> (sockaddr_un, socklen_t) {
        var address = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count + 1 <= capacity else { throw UnixSocketError.invalidPath(path) }
        address.sun_family = sa_family_t(AF_UNIX)
        path.withCString { source in
            withUnsafeMutablePointer(to: &address.sun_path) { destination in
                destination.withMemoryRebound(to: CChar.self, capacity: capacity) { target in
                    _ = strcpy(target, source)
                }
            }
        }
        let size = MemoryLayout<sa_family_t>.size + path.utf8.count + 1
        return (address, socklen_t(size))
    }

    fileprivate static func streamType() -> Int32 {
        #if canImport(Darwin)
            Int32(SOCK_STREAM)
        #else
            Int32(SOCK_STREAM.rawValue)
        #endif
    }

    fileprivate static func sendFlags() -> Int32 {
        #if canImport(Darwin)
            0
        #else
            Int32(MSG_NOSIGNAL)
        #endif
    }

    fileprivate static func configureNoSignal(_ fd: Int32) {
        #if canImport(Darwin)
            var enabled: Int32 = 1
            _ = setsockopt(
                fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    fileprivate static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                #if canImport(Darwin)
                    let count = Darwin.send(
                        descriptor, base.advanced(by: offset), rawBuffer.count - offset,
                        sendFlags())
                #elseif canImport(Glibc)
                    let count = Glibc.send(
                        descriptor, base.advanced(by: offset), rawBuffer.count - offset,
                        sendFlags())
                #endif
                if count < 0 {
                    if errno == EINTR { continue }
                    throw UnixSocketError.system(operation: "send", code: errno)
                }
                offset += count
            }
        }
    }
}

/// Synchronous one-request client used by the CLI and integration tests.
public struct UnixSocketClient: Sendable {
    public var connectTimeout: TimeInterval
    public var readTimeout: TimeInterval

    public init(connectTimeout: TimeInterval = 1, readTimeout: TimeInterval = 3) {
        self.connectTimeout = connectTimeout
        self.readTimeout = readTimeout
    }

    public func exchange(
        _ request: Request,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> [Response] {
        try exchange(request, at: SocketPaths.client(environment: environment))
    }

    /// Opens a long-lived subscription. The callback receives each response and
    /// returns false to stop the stream. A 15 s inter-line read timeout applies:
    /// ticks arrive every 5 s, so silence means a hung daemon.
    public func stream(
        _ request: Request,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        onResponse: @escaping (Response) -> Bool
    ) throws {
        try stream(
            request, at: SocketPaths.client(environment: environment), onResponse: onResponse)
    }

    public func stream(
        _ request: Request,
        at path: String,
        onResponse: @escaping (Response) -> Bool
    ) throws {
        let descriptor = socket(AF_UNIX, UnixSocket.streamType(), 0)
        guard descriptor >= 0 else {
            throw UnixSocketError.system(operation: "socket", code: errno)
        }
        defer { _ = close(descriptor) }
        UnixSocket.configureNoSignal(descriptor)
        try setTimeout(15, option: SO_RCVTIMEO, descriptor: descriptor)
        try setTimeout(15, option: SO_SNDTIMEO, descriptor: descriptor)

        let (address, length) = try UnixSocket.makeAddress(path: path)
        try connectWithTimeout(descriptor, address: address, length: length)
        let bytes = try ProtocolCodec.encodeLine(request)
        try writeAll(bytes, descriptor: descriptor)

        var buffer = LineBuffer()
        var bytesRead = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = recv(descriptor, &bytesRead, bytesRead.count, 0)
            if count == 0 {
                try buffer.finish()
                return
            }
            if count < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    do { try buffer.finish() } catch {}
                    throw UnixSocketError.streamTimedOut
                }
                throw UnixSocketError.system(operation: "recv", code: errno)
            }
            for line in try buffer.append(Data(bytesRead.prefix(count))) {
                let response = try ProtocolCodec.decode(Response.self, line: line)
                if !onResponse(response) { return }
            }
        }
    }

    /// Sends one request and reads one response. Unary ops always yield exactly
    /// one row; connections stay open server-side, so this never waits for EOF.
    /// Use `stream` for `subscribe`.
    public func exchange(_ request: Request, at path: String) throws -> [Response] {
        let descriptor = socket(AF_UNIX, UnixSocket.streamType(), 0)
        guard descriptor >= 0 else {
            throw UnixSocketError.system(operation: "socket", code: errno)
        }
        defer { _ = close(descriptor) }
        UnixSocket.configureNoSignal(descriptor)
        try setTimeout(readTimeout, option: SO_RCVTIMEO, descriptor: descriptor)
        try setTimeout(readTimeout, option: SO_SNDTIMEO, descriptor: descriptor)

        let (address, length) = try UnixSocket.makeAddress(path: path)
        try connectWithTimeout(descriptor, address: address, length: length)
        let bytes = try ProtocolCodec.encodeLine(request)
        try writeAll(bytes, descriptor: descriptor)

        var buffer = LineBuffer()
        var bytesRead = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = recv(descriptor, &bytesRead, bytesRead.count, 0)
            if count == 0 {
                try buffer.finish()
                return []
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw UnixSocketError.system(operation: "recv", code: errno)
            }
            for line in try buffer.append(Data(bytesRead.prefix(count))) {
                return [try ProtocolCodec.decode(Response.self, line: line)]
            }
        }
    }

    private func connectWithTimeout(_ fd: Int32, address: sockaddr_un, length: socklen_t) throws {
        let originalFlags = fcntl(fd, F_GETFL, 0)
        guard originalFlags >= 0, fcntl(fd, F_SETFL, originalFlags | O_NONBLOCK) == 0 else {
            throw UnixSocketError.system(operation: "fcntl", code: errno)
        }
        defer { _ = fcntl(fd, F_SETFL, originalFlags) }

        let result = withUnsafePointer(to: address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, length)
            }
        }
        if result == 0 { return }
        guard errno == EINPROGRESS else {
            throw UnixSocketError.system(operation: "connect", code: errno)
        }

        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let wait = poll(&descriptor, 1, Int32(max(connectTimeout * 1000, 1)))
        guard wait > 0 else {
            if wait == 0 { throw UnixSocketError.connectionTimedOut }
            if errno == EINTR { throw UnixSocketError.connectionTimedOut }
            throw UnixSocketError.system(operation: "poll", code: errno)
        }
        var socketError: Int32 = 0
        var errorLength = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorLength) == 0 else {
            throw UnixSocketError.system(operation: "getsockopt(SO_ERROR)", code: errno)
        }
        guard socketError == 0 else {
            throw UnixSocketError.system(operation: "connect", code: socketError)
        }
    }

    private func setTimeout(_ timeout: TimeInterval, option: Int32, descriptor: Int32) throws {
        let micros = max(Int((timeout * 1_000_000).rounded()), 1)
        var value = timeval(
            tv_sec: micros / 1_000_000,
            tv_usec: suseconds_t(micros % 1_000_000)
        )
        guard
            setsockopt(
                descriptor, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<timeval>.size)) == 0
        else {
            throw UnixSocketError.system(operation: "setsockopt(timeout)", code: errno)
        }
    }

    private func writeAll(_ data: Data, descriptor: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let count = send(
                    descriptor, base.advanced(by: offset), rawBuffer.count - offset,
                    UnixSocket.sendFlags())
                if count < 0 {
                    if errno == EINTR { continue }
                    throw UnixSocketError.system(operation: "send", code: errno)
                }
                offset += count
            }
        }
    }
}

/// A live server-side connection. The handler sends any number of responses and
/// watches `isClosed` to drop subscriptions.
public final class ServerConnection: @unchecked Sendable {
    private let lock = NSLock()
    private let descriptor: Int32
    private var closed = false

    init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    /// Sends one response line. Returns false when the peer is gone.
    @discardableResult
    public func send(_ response: Response) -> Bool {
        let data: Data
        do {
            data = try ProtocolCodec.encodeLine(response)
        } catch {
            return false
        }
        lock.lock()
        guard !closed else {
            lock.unlock()
            return false
        }
        let descriptor = self.descriptor
        lock.unlock()
        do {
            try UnixSocket.writeAll(data, to: descriptor)
            return true
        } catch {
            markClosed()
            return false
        }
    }

    fileprivate func markClosed() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    /// Marks the connection closed and shuts the socket down, so both peers
    /// observe EOF. The serve loop then releases the descriptor.
    public func close() {
        lock.lock()
        let descriptor = self.descriptor
        let already = closed
        closed = true
        lock.unlock()
        if !already {
            _ = shutdown(descriptor, Int32(SHUT_RDWR))
        }
    }
}

/// Concurrent streaming NDJSON server. Each accepted connection runs on its own
/// dispatch work item, and a connection handles any number of requests, so
/// `subscribe` and `ack` can share one connection.
public final class UnixSocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Request, PeerCredentials, ServerConnection) -> Void
    public typealias LegacyHandler = @Sendable (Request, PeerCredentials) -> [Response]

    /// At most this many connections are served at once; extras are closed.
    public static let defaultMaxConnections = 32

    private let path: String
    private let handler: Handler
    private let maxConnections: Int
    private let lock = NSLock()
    private var listeningDescriptor: Int32 = -1
    private var running = false
    private var liveConnections = 0

    public init(
        path: String, handler: @escaping Handler, maxConnections: Int = defaultMaxConnections
    ) {
        self.path = path
        self.handler = handler
        self.maxConnections = max(1, maxConnections)
    }

    /// Thin adapter preserving the one-shot handler: each request's rows are sent
    /// on its connection, which then stays open for further requests.
    public init(
        path: String, handler legacy: @escaping LegacyHandler,
        maxConnections: Int = defaultMaxConnections
    ) {
        self.path = path
        self.maxConnections = max(1, maxConnections)
        let wrapped = legacy
        self.handler = { request, peer, connection in
            for response in wrapped(request, peer) {
                if !connection.send(response) { break }
            }
        }
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        _ = unlink(path)
        let (address, length) = try UnixSocket.makeAddress(path: path)
        let descriptor = socket(AF_UNIX, UnixSocket.streamType(), 0)
        guard descriptor >= 0 else {
            throw UnixSocketError.system(operation: "socket", code: errno)
        }
        let bindResult = withUnsafePointer(to: address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length)
            }
        }
        guard bindResult == 0 else {
            let code = errno
            _ = close(descriptor)
            throw UnixSocketError.system(operation: "bind", code: code)
        }
        path.withCString { _ = chmod($0, mode_t(0o666)) }
        guard listen(descriptor, 16) == 0 else {
            let code = errno
            _ = close(descriptor)
            _ = unlink(path)
            throw UnixSocketError.system(operation: "listen", code: code)
        }
        listeningDescriptor = descriptor
        running = true
        DispatchQueue.global(qos: .utility).async { [weak self] in self?.acceptLoop() }
    }

    public func stop() {
        lock.lock()
        let descriptor = listeningDescriptor
        let ownedSocket = running
        listeningDescriptor = -1
        running = false
        lock.unlock()
        if descriptor >= 0 {
            _ = shutdown(descriptor, Int32(SHUT_RDWR))
            _ = close(descriptor)
        }
        if ownedSocket { _ = unlink(path) }
    }

    deinit { stop() }

    private func acceptLoop() {
        while true {
            lock.lock()
            let descriptor = listeningDescriptor
            let shouldRun = running
            lock.unlock()
            guard shouldRun, descriptor >= 0 else { return }
            let client = accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                lock.lock()
                let stillRunning = running
                lock.unlock()
                if stillRunning { continue }
                return
            }
            UnixSocket.configureNoSignal(client)
            lock.lock()
            liveConnections += 1
            let overLimit = liveConnections > maxConnections
            lock.unlock()
            if overLimit {
                _ = close(client)
                decrementLive()
                continue
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.serve(client)
                self?.decrementLive()
            }
        }
    }

    private func decrementLive() {
        lock.lock()
        liveConnections = max(0, liveConnections - 1)
        lock.unlock()
    }

    private func serve(_ descriptor: Int32) {
        let connection = ServerConnection(descriptor: descriptor)
        defer {
            connection.markClosed()
            _ = close(descriptor)
        }
        do {
            let credentials = try UnixSocket.peerCredentials(fileDescriptor: descriptor)
            var buffer = LineBuffer()
            var bytes = [UInt8](repeating: 0, count: 8192)
            while !connection.isClosed {
                let count = recv(descriptor, &bytes, bytes.count, 0)
                if count == 0 {
                    try buffer.finish()
                    return
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    return
                }
                let lines = try buffer.append(Data(bytes.prefix(count)))
                guard !lines.isEmpty else { continue }
                for line in lines {
                    let request = try ProtocolCodec.decode(Request.self, line: line)
                    if request.version != RoostIPC.version {
                        connection.send(
                            Response(
                                id: request.id,
                                state: StateSnapshot(),
                                error: IPCError(
                                    code: .version, message: "Protocol version is not supported.",
                                    hint: "Use a roost client that supports v1.")
                            ))
                    } else {
                        handler(request, credentials, connection)
                    }
                    if connection.isClosed { return }
                }
            }
        } catch {
            return
        }
    }
}
