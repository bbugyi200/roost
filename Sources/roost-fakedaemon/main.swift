import Foundation
import RoostIPC
import RoostTestSupport

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

func usage(exitCode: Int32 = 2) -> Never {
    FileHandle.standardError.write(
        Data(
            "Usage: roost-fakedaemon [--socket PATH] [--scenario off|on|ending-soon|session-cycle|problem|not-installed|ERROR_CODE]\n"
                .utf8))
    exit(exitCode)
}

let arguments = Array(CommandLine.arguments.dropFirst())
var socketPath = "/tmp/roost-fakedaemon.sock"
var scenarioName = "off"
var cursor = 0
while cursor < arguments.count {
    switch arguments[cursor] {
    case "--socket":
        cursor += 1
        guard cursor < arguments.count else { usage() }
        socketPath = arguments[cursor]
    case "--scenario":
        cursor += 1
        guard cursor < arguments.count else { usage() }
        scenarioName = arguments[cursor]
    case "--help", "-h":
        usage(exitCode: 0)
    default:
        usage()
    }
    cursor += 1
}

guard let scenario = FakeDaemonScenario.parse(scenarioName) else { usage() }
let daemon = FakeDaemon(scenario: scenario)
// One unbuffered `ack <event_id>` line per acknowledgement, so dev loops can count acks.
daemon.observeAcknowledgements { eventID in
    FileHandle.standardOutput.write(Data("ack \(eventID)\n".utf8))
}
do {
    try daemon.startSocket(at: socketPath)
    print("roost-fakedaemon listening at \(socketPath) (scenario: \(scenarioName))")
    RunLoop.main.run()
} catch {
    FileHandle.standardError.write(Data("roost-fakedaemon: \(error)\n".utf8))
    exit(1)
}
