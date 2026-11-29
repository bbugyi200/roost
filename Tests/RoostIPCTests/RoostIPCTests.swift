import Foundation
import RoostTestSupport
import Testing

@testable import RoostIPC

struct RoostIPCTests {
    @Test func requestUsesV1NDJSONFieldNamesAndIgnoresUnknownFields() throws {
        let request = Request(
            id: "req-1", operation: .on, durationSeconds: 7200, floorPercent: 20,
            origin: "ssh{athena}")
        let encoded = try ProtocolCodec.encodeLine(request)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(text.contains("\"v\":1"))
        #expect(text.contains("\"op\":\"on\""))
        #expect(text.contains("\"duration_s\":7200"))
        #expect(text.contains("\"floor_pct\":20"))
        let json = Data(#"{"v":1,"id":"req-2","op":"status","future_field":{"ignored":true}}"#.utf8)
        let decoded = try ProtocolCodec.decode(Request.self, line: json)
        #expect(decoded.id == "req-2")
        #expect(decoded.operation == .status)
    }

    @Test func socketOverrideAppliesToClientsButNeverToDaemon() {
        let environment = ["ROOST_SOCKET": "/tmp/roost-test.sock"]
        #expect(SocketPaths.client(environment: environment) == "/tmp/roost-test.sock")
        #expect(SocketPaths.client(environment: [:]) == SocketPaths.daemon)
        #expect(SocketPaths.daemonPath(environment: environment) == SocketPaths.daemon)
    }

    @Test func responseContainsFullSchemaSnapshotAndTypedErrors() throws {
        let state = StateSnapshot(
            active: true,
            session: SessionSnapshot(
                id: "s1", endsAt: "2026-11-27T20:00:00Z", remainingSeconds: 600, floorPercent: 20,
                origin: "cli", maxEndsAt: "2026-11-28T02:00:00Z"),
            battery: BatterySnapshot(percent: 61, onAC: false, charging: false, temperatureC: 31.2),
            lid: "closed",
            thermal: "nominal",
            projectedEnd: ProjectionSnapshot(at: "2026-11-27T19:30:00Z"),
            sshSessions: [SSHSessionSnapshot(host: "athena", count: 2)],
            last: LastSessionSnapshot(startedAt: "a", endedAt: "b", reason: "time", slept: true)
        )
        let response = Response(
            id: "req-1",
            state: state,
            error: IPCError(code: .belowFloor, message: "Low battery.", hint: "Plug in."),
            log: [SessionLogEntry(startedAt: "a", endedAt: "b", reason: "time", slept: true)]
        )
        let decoded = try ProtocolCodec.decode(
            Response.self, line: ProtocolCodec.encodeLine(response))
        #expect(decoded == response)
        #expect(decoded.state.schemaVersion == 1)
        #expect(decoded.error?.code == .belowFloor)
        #expect(decoded.log?.count == 1)
        #expect(ErrorCode.allCases.count == 10)
    }

    @Test func eventAdditiveDetailsRoundTripAndOldEventsStillDecode() throws {
        let event = Event(
            type: .ending, eventID: "e1", needAck: true, reasonCode: "deadline",
            reason: "Time is up.", sleepExpected: true)
        let encoded = try ProtocolCodec.encodeLine(event)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(text.contains("\"reason_code\":\"deadline\""))
        #expect(text.contains("\"sleep_expected\":true"))
        #expect(try ProtocolCodec.decode(Event.self, line: encoded) == event)

        let old = try ProtocolCodec.decode(
            Event.self,
            line: Data(#"{"type":"warning","event_id":"old","need_ack":true}"#.utf8))
        #expect(old.type == .warning)
        #expect(old.warning == nil)
        #expect(old.sleepExpected == nil)
        #expect(old.reason == nil)
    }

    @Test func endingSoonPredicateIsSharedAndUsesProvidedThresholds() {
        let active = StateSnapshot(
            active: true,
            session: SessionSnapshot(
                id: "s", endsAt: "x", remainingSeconds: 601, floorPercent: 20,
                origin: "cli", maxEndsAt: "x"),
            battery: BatterySnapshot(percent: 26), thermal: "nominal")
        #expect(!active.isEndingSoon())
        #expect(active.isEndingSoon(floorGap: 6))
        var fair = active
        fair.thermal = "fair"
        #expect(fair.isEndingSoon())
        var critical = active
        critical.thermal = "critical"
        #expect(!critical.isEndingSoon())
    }

    @Test func lineBufferHandlesFragmentedAndMultipleLines() throws {
        var buffer = LineBuffer()
        #expect(try buffer.append(Data("{\"a\"".utf8)).isEmpty)
        let lines = try buffer.append(Data("}\nsecond\n".utf8))
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["{\"a\"}", "second"])
        try buffer.finish()
    }

    @Test func lineBufferEnforcesMaximumOnPartialAndCompleteLines() throws {
        var accepted = LineBuffer(maximumLineBytes: 8)
        #expect(try accepted.append(Data("1234567\n".utf8)) == [Data("1234567".utf8)])
        var partial = LineBuffer(maximumLineBytes: 8)
        #expect(throws: ProtocolError.self) { try partial.append(Data("12345678".utf8)) }
        var complete = LineBuffer(maximumLineBytes: 8)
        #expect(throws: ProtocolError.self) { try complete.append(Data("12345678\n".utf8)) }
        #expect(throws: ProtocolError.self) {
            try ProtocolCodec.encodeLine(String(repeating: "x", count: RoostIPC.maximumLineBytes))
        }
    }

    @Test func protocolCodecRejectsMalformedAndIncompleteLines() throws {
        #expect(throws: ProtocolError.self) {
            try ProtocolCodec.decode(Request.self, line: Data("nope".utf8))
        }
        var partial = LineBuffer()
        #expect(try partial.append(Data("{\"v\":1}".utf8)).isEmpty)
        #expect(throws: ProtocolError.self) { try partial.finish() }
    }

    @Test func fakeDaemonScriptsStatusesRefusalsAndEventStreams() {
        #expect(FakeDaemonScenario.parse("ending-soon") != nil)
        #expect(FakeDaemonScenario.parse("below-floor") == .refusal(.belowFloor))
        #expect(FakeDaemonScenario.parse("unknown") == nil)
        let off = FakeDaemon(scenario: .off).handle(Request(operation: .status))[0]
        #expect(!off.state.active)
        #expect(off.state.daemon.reachable)

        let onDaemon = FakeDaemon(scenario: .off)
        let started = onDaemon.handle(
            Request(operation: .on, durationSeconds: 3600, floorPercent: 25, origin: "ssh{athena}"))[
                0]
        #expect(started.state.active)
        #expect(started.state.session?.floorPercent == 25)
        #expect(started.state.session?.origin == "ssh{athena}")

        let refusal = FakeDaemon(scenario: .refusal(.belowFloor)).handle(Request(operation: .on))[0]
        #expect(refusal.error?.code == .belowFloor)

        let history = [
            SessionLogEntry(startedAt: "new-start", endedAt: "new-end", reason: "timer"),
            SessionLogEntry(startedAt: "old-start", endedAt: "old-end", reason: "stopped"),
        ]
        let log = FakeDaemon(scenario: .off, log: history)
            .handle(Request(operation: .log, limit: 1))[0]
        #expect(log.log == [history[0]])

        let unavailable = FakeDaemon(scenario: .notInstalled).handle(Request(operation: .status))[0]
        #expect(!unavailable.state.daemon.reachable)

        let script = [
            Event(type: .state),
            Event(type: .warning, detail: "ending soon"),
            Event(type: .ending, eventID: "end-1", needAck: true),
            Event(type: .ended),
        ]
        let stream = FakeDaemon(scenario: .on, events: script).handle(
            Request(operation: .subscribe))
        #expect(stream.compactMap(\.event) == script)
        #expect(stream.allSatisfy { $0.state.schemaVersion == 1 })
        let endingSoon = FakeDaemon(scenario: .endingSoon)
            .handle(Request(operation: .subscribe))
        #expect(endingSoon.compactMap(\.event).contains { $0.type == .warning })
    }

    @Test func fakeDaemonSupportsUnixSocketRoundTripAndPeerCredentials() throws {
        let path = "/tmp/roost-\(UUID().uuidString.prefix(8)).sock"
        let daemon = FakeDaemon(
            scenario: .on,
            events: [Event(type: .state), Event(type: .ending, eventID: "e", needAck: true)])
        try daemon.startSocket(at: path)
        defer { daemon.stopSocket() }

        let response = try UnixSocketClient().exchange(
            Request(id: "status-1", operation: .status), environment: ["ROOST_SOCKET": path])
        #expect(response.count == 1)
        #expect(response[0].id == "status-1")
        #expect(response[0].state.active)

        var events: [Response] = []
        try UnixSocketClient().stream(
            Request(id: "subscribe-1", operation: .subscribe), at: path
        ) { response in
            events.append(response)
            return events.count < 2
        }
        #expect(events.count == 2)
        #expect(events.last?.event?.needAck == true)
    }

    @Test func serverRejectsWrongProtocolVersionWithTypedError() throws {
        let path = "/tmp/roost-\(UUID().uuidString.prefix(8)).sock"
        let daemon = FakeDaemon()
        try daemon.startSocket(at: path)
        defer { daemon.stopSocket() }
        let response = try UnixSocketClient().exchange(
            Request(operation: .status, version: 2), at: path)
        #expect(response.first?.error?.code == .version)
    }

    @Test func unixServerSuppliesAuthenticatedPeerCredentialsToHandler() throws {
        let path = "/tmp/roost-\(UUID().uuidString.prefix(8)).sock"
        let server = UnixSocketServer(path: path) { request, peer in
            var state = StateSnapshot()
            state.daemon.version = "peer-uid-\(peer.userID)-gid-\(peer.groupID)"
            return [Response(id: request.id, state: state)]
        }
        try server.start()
        defer { server.stop() }
        let response = try UnixSocketClient().exchange(Request(operation: .status), at: path)
        #expect(response.first?.state.daemon.version.hasPrefix("peer-uid-") == true)
    }
}
