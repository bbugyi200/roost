import Foundation
import Testing

@testable import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

struct StreamingTests {
    @Test func concurrentClientsAreServedInParallel() throws {
        let path = uniqueSocketPath()
        let server = UnixSocketServer(path: path) { request, _ in
            [Response(id: request.id, state: StateSnapshot())]
        }
        try server.start()
        defer { server.stop() }
        let group = DispatchGroup()
        let counter = LockedCounter()
        for index in 0..<16 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                do {
                    let response = try UnixSocketClient().exchange(
                        Request(id: "req-\(index)", operation: .status), at: path)
                    if response.first?.id == "req-\(index)" { counter.increment() }
                } catch {}
            }
        }
        #expect(group.wait(timeout: .now() + 15) == .success)
        #expect(counter.value == 16)
    }

    @Test func oneConnectionHandlesManyRequests() throws {
        let path = uniqueSocketPath()
        let server = UnixSocketServer(path: path) { request, _, connection in
            connection.send(Response(id: request.id, state: StateSnapshot()))
        }
        try server.start()
        defer { server.stop() }
        let fd = try connectSocket(at: path)
        defer { _ = close(fd) }
        for index in 0..<5 {
            try writeLine(Request(id: "req-\(index)", operation: .status), to: fd)
            let response = try readResponse(from: fd, timeout: 5)
            #expect(response.id == "req-\(index)")
        }
    }

    @Test func subscriberAndAckShareOneConnection() throws {
        let path = uniqueSocketPath()
        let server = UnixSocketServer(path: path) { request, _, connection in
            if request.operation == .subscribe {
                connection.send(
                    Response(
                        id: request.id, state: StateSnapshot(),
                        event: Event(type: .state)))
            } else if request.operation == .ack {
                connection.send(
                    Response(
                        id: request.id, state: StateSnapshot(),
                        event: Event(type: .state, detail: "acked")))
            }
        }
        try server.start()
        defer { server.stop() }
        let fd = try connectSocket(at: path)
        defer { _ = close(fd) }
        try writeLine(Request(id: "sub-1", operation: .subscribe), to: fd)
        #expect(try readResponse(from: fd, timeout: 5).event?.type == .state)
        try writeLine(Request(id: "ack-1", operation: .ack, eventID: "e-1"), to: fd)
        let acked = try readResponse(from: fd, timeout: 5)
        #expect(acked.id == "ack-1")
        #expect(acked.event?.detail == "acked")
    }

    @Test func streamStopsWhenCallbackSaysSo() throws {
        let path = uniqueSocketPath()
        let server = UnixSocketServer(path: path) { request, _, connection in
            for index in 0..<100 {
                guard
                    connection.send(
                        Response(
                            id: request.id, state: StateSnapshot(),
                            event: Event(type: .state, detail: "tick-\(index)")))
                else { break }
            }
        }
        try server.start()
        defer { server.stop() }
        var received = 0
        try UnixSocketClient().stream(Request(operation: .subscribe), at: path) { _ in
            received += 1
            return received < 3
        }
        #expect(received == 3)
    }

    @Test func streamEndsWhenServerCloses() throws {
        let path = uniqueSocketPath()
        let server = UnixSocketServer(path: path) { request, _, connection in
            for index in 0..<2 {
                connection.send(
                    Response(
                        id: request.id, state: StateSnapshot(),
                        event: Event(type: .state, detail: "tick-\(index)")))
            }
            connection.close()
        }
        try server.start()
        defer { server.stop() }
        var details: [String] = []
        try UnixSocketClient().stream(Request(operation: .subscribe), at: path) { response in
            if let detail = response.event?.detail { details.append(detail) }
            return true
        }
        #expect(details == ["tick-0", "tick-1"])
    }

    @Test func connectionsBeyondTheLimitAreClosed() throws {
        let path = uniqueSocketPath()
        let server = UnixSocketServer(
            path: path,
            handler: { request, _ in
                [Response(id: request.id, state: StateSnapshot())]
            }, maxConnections: 1)
        try server.start()
        defer { server.stop() }
        // Occupy the single slot with a connection that stays open.
        let held = try connectSocket(at: path)
        defer { _ = close(held) }
        try writeLine(Request(id: "held", operation: .status), to: held)
        _ = try readResponse(from: held, timeout: 5)
        // The next connection is over the limit and is closed at once. The close
        // can win the race against our first send, so a send failure is fine.
        let extra = try connectSocket(at: path)
        defer { _ = close(extra) }
        _ = try? writeLine(Request(id: "extra", operation: .status), to: extra)
        #expect(throws: UnixSocketError.self) {
            _ = try readResponse(from: extra, timeout: 5)
        }
    }

    @Test func socketFileIsWorldAccessible() throws {
        let path = uniqueSocketPath()
        let server = UnixSocketServer(path: path) { request, _ in
            [Response(id: request.id, state: StateSnapshot())]
        }
        try server.start()
        defer { server.stop() }
        let permissions =
            (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
            as? NSNumber)?.intValue
        #expect(permissions == 0o666)
    }

    @Test func additiveV1FieldsRoundTrip() throws {
        let request = Request(operation: .off, sleep: .never, reason: "uninstall", eventID: "e-1")
        let decodedRequest = try ProtocolCodec.decode(
            Request.self, line: ProtocolCodec.encodeLine(request))
        #expect(decodedRequest == request)
        #expect(decodedRequest.sleep == .never)
        #expect(decodedRequest.reason == "uninstall")
        let wire = String(
            decoding: try ProtocolCodec.encodeLine(request), as: UTF8.self)
        #expect(wire.contains("\"sleep\":\"never\""))
        #expect(wire.contains("\"reason\":\"uninstall\""))

        let state = StateSnapshot(
            last: LastSessionSnapshot(
                startedAt: "a", endedAt: "b", reason: "time", slept: true,
                id: "s-1", origin: "ssh{athena}", reasonCode: "deadline",
                sleep: "confirmed", wokeAt: "c"),
            problem: ProblemSnapshot(code: "foreign_flag", message: "m", hint: "h")
        )
        let decoded = try ProtocolCodec.decode(
            Response.self,
            line: ProtocolCodec.encodeLine(
                Response(
                    id: "r-1", state: state,
                    log: [
                        SessionLogEntry(
                            startedAt: "a", endedAt: "b", reason: "time", slept: false,
                            id: "s-2", origin: "cli", reasonCode: "stopped",
                            sleep: "requested", wokeAt: nil)
                    ])))
        #expect(decoded.state.problem?.code == "foreign_flag")
        #expect(decoded.state.last?.id == "s-1")
        #expect(decoded.state.last?.reasonCode == "deadline")
        #expect(decoded.state.last?.sleep == "confirmed")
        #expect(decoded.state.last?.wokeAt == "c")
        #expect(decoded.log?.first?.sleep == "requested")
        #expect(decoded.log?.first?.reasonCode == "stopped")
    }

    @Test func oldClientsIgnoreUnknownFields() throws {
        let json = Data(
            """
            {"v":1,"id":"r-1","state":{"schema_version":1,"daemon":{"version":"0.1.0",\
            "reachable":true},"active":false,"battery":{"pct":80,"on_ac":false,\
            "charging":false},"lid":"open","thermal":"nominal","ssh_sessions":[],\
            "problem":{"code":"foreign_flag","message":"m","hint":"h"}},\
            "future_field":{"nested":true}}
            """.utf8)
        let decoded = try ProtocolCodec.decode(Response.self, line: json)
        #expect(decoded.state.problem?.code == "foreign_flag")
        #expect(decoded.id == "r-1")
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private func uniqueSocketPath() -> String {
    "/tmp/roost-stream-\(UUID().uuidString.prefix(8)).sock"
}

private func connectSocket(at path: String) throws -> Int32 {
    #if canImport(Darwin)
        let streamType = Int32(SOCK_STREAM)
    #else
        let streamType = Int32(SOCK_STREAM.rawValue)
    #endif
    let fd = socket(AF_UNIX, streamType, 0)
    guard fd >= 0 else { throw UnixSocketError.system(operation: "socket", code: errno) }
    #if canImport(Darwin)
        var noSignal: Int32 = 1
        guard
            setsockopt(
                fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0
        else {
            let code = errno
            _ = close(fd)
            throw UnixSocketError.system(operation: "setsockopt(SO_NOSIGPIPE)", code: code)
        }
    #endif
    var address = sockaddr_un()
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard path.utf8.count + 1 <= capacity else {
        _ = close(fd)
        throw UnixSocketError.invalidPath(path)
    }
    address.sun_family = sa_family_t(AF_UNIX)
    path.withCString { source in
        withUnsafeMutablePointer(to: &address.sun_path) { destination in
            destination.withMemoryRebound(to: CChar.self, capacity: capacity) { target in
                _ = strcpy(target, source)
            }
        }
    }
    let size = MemoryLayout<sa_family_t>.size + path.utf8.count + 1
    let result = withUnsafePointer(to: address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(size))
        }
    }
    guard result == 0 else {
        let code = errno
        _ = close(fd)
        throw UnixSocketError.system(operation: "connect", code: code)
    }
    return fd
}

private func writeLine(_ request: Request, to fd: Int32) throws {
    #if canImport(Darwin)
        let flags: Int32 = 0
    #else
        let flags: Int32 = Int32(MSG_NOSIGNAL)
    #endif
    let data = try ProtocolCodec.encodeLine(request)
    try data.withUnsafeBytes { rawBuffer in
        var offset = 0
        while offset < rawBuffer.count {
            let count = send(
                fd, rawBuffer.baseAddress!.advanced(by: offset), rawBuffer.count - offset,
                flags)
            if count < 0 {
                if errno == EINTR { continue }
                throw UnixSocketError.system(operation: "send", code: errno)
            }
            offset += count
        }
    }
}

private func readResponse(from fd: Int32, timeout: TimeInterval) throws -> Response {
    let micros = max(Int((timeout * 1_000_000).rounded()), 1)
    var value = timeval(tv_sec: micros / 1_000_000, tv_usec: .init(micros % 1_000_000))
    guard
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size)) == 0
    else {
        throw UnixSocketError.system(operation: "setsockopt(timeout)", code: errno)
    }
    var buffer = LineBuffer()
    var bytes = [UInt8](repeating: 0, count: 8192)
    while true {
        let count = recv(fd, &bytes, bytes.count, 0)
        if count == 0 {
            try buffer.finish()
            throw UnixSocketError.connectionTimedOut
        }
        if count < 0 {
            if errno == EINTR { continue }
            throw UnixSocketError.system(operation: "recv", code: errno)
        }
        for line in try buffer.append(Data(bytes.prefix(count))) {
            return try ProtocolCodec.decode(Response.self, line: line)
        }
    }
}
