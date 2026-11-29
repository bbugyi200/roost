import Darwin
import Dispatch
import Foundation
import RoostCore
import RoostIPC
import RoostService

private struct VersionPayload: Encodable {
    var schemaVersion = RoostCore.schemaVersion
    var version: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case version
    }
}

private struct ProbeReadings: Encodable {
    var batteryPercent: Int?
    var onAC: Bool
    var charging: Bool
    var packTemperatureC: Double?
    var lid: LidState
    var thermal: ThermalState
    var deskMode: Bool?
    var flag: FlagState
    var consoleUID: UInt32?

    enum CodingKeys: String, CodingKey {
        case batteryPercent = "battery_pct"
        case onAC = "on_ac"
        case charging
        case packTemperatureC = "pack_temperature_c"
        case lid
        case thermal
        case deskMode = "desk_mode"
        case flag
        case consoleUID = "console_uid"
    }

    init(_ readings: Readings) {
        batteryPercent = readings.batteryPercent
        onAC = readings.onAC
        charging = readings.charging
        packTemperatureC = readings.packTemperatureC
        lid = readings.lid
        thermal = readings.thermal
        deskMode = readings.deskMode
        flag = readings.flag
        consoleUID = readings.consoleUID
    }
}

private struct ProbePayload: Encodable {
    var schemaVersion = RoostCore.schemaVersion
    var readings: ProbeReadings
    var consoleUser: String
    var sshSessions: [SSHSessionSnapshot]
    var bootID: String?
    var ioRegistry: [String: String]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case readings
        case consoleUser = "console_user"
        case sshSessions = "ssh_sessions"
        case bootID = "boot_id"
        case ioRegistry = "io_registry"
    }
}

public enum RoostDaemon {
    public static let version = RoostCore.version

    /// Entry point for the macOS-only executable.
    public static func main(arguments: [String]) -> Int32 {
        guard let command = arguments.first else { return usage() }
        let options = Array(arguments.dropFirst())
        switch command {
        case "run":
            guard options.isEmpty else { return usage() }
            return run()
        case "failsafe":
            return failsafe(options: options)
        case "probe":
            guard options.isEmpty || options == ["--json"] else { return usage() }
            return probe(json: options == ["--json"])
        case "version":
            guard options.isEmpty || options == ["--json"] else { return usage() }
            return printVersion(json: options == ["--json"])
        default:
            return usage()
        }
    }

    private static func run() -> Int32 {
        guard geteuid() == 0 else {
            writeError("roostd run requires effective uid 0")
            return 1
        }

        let logger = OSServiceLogger()
        let layout = MachineLayout.production
        let sensors = IOKitSensors()
        let flag = PmsetFlag()
        let sleep = IOPMSleep()
        let notifier = OsascriptNotifier()
        let runtime = DaemonRuntime(
            store: FileStore(layout: layout),
            layout: layout,
            sensors: sensors,
            flag: flag,
            sleep: sleep,
            displaySleeper: PmsetDisplaySleeper(),
            notifier: notifier,
            sshSessions: UtmpxSessions(),
            hostResolver: SystemHostResolver(),
            logger: logger,
            daemonVersion: version
        )

        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination.setEventHandler { runtime.handleTermination() }
        termination.resume()
        do {
            try runtime.start()
        } catch {
            logger.error("roostd startup failed: \(error)")
            return 1
        }
        dispatchMain()
    }

    private static func failsafe(options: [String]) -> Int32 {
        var force = false
        var reason: StopReason?
        var index = 0
        while index < options.count {
            switch options[index] {
            case "--force":
                guard !force else { return usage() }
                force = true
            case "--reason":
                guard reason == nil, index + 1 < options.count,
                    options[index + 1] == "uninstall"
                else { return usage() }
                reason = .uninstall
                index += 1
            default:
                return usage()
            }
            index += 1
        }
        guard force == (reason != nil) else { return usage() }
        guard geteuid() == 0 else {
            writeError("roostd failsafe requires effective uid 0")
            return 1
        }

        let logger = OSServiceLogger()
        let layout = MachineLayout.production
        let store = FileStore(layout: layout)
        let sensors = IOKitSensors()
        let flag = PmsetFlag()
        let sleep = IOPMSleep()
        let notifier = OsascriptNotifier()
        let transaction = EndTransaction(
            store: store,
            clock: SystemClock(),
            sensors: sensors,
            flag: flag,
            sleep: sleep,
            notifier: notifier,
            ackWaiter: NoAckWaiter()
        )
        let failsafe = Failsafe(
            store: store,
            clock: SystemClock(),
            sensors: sensors,
            flag: flag,
            endTransaction: transaction,
            statusProbe: SocketDaemonStatusProbe(path: layout.socketURL.path),
            serviceControl: LaunchctlControl(logger: logger)
        )
        let report = failsafe.run(force: force, reason: reason ?? .uninstall)
        logger.info("failsafe: \(report.action), exit \(report.exitCode)")
        if !force {
            // Scheduled passes leave a stamp for `roost doctor`.
            let stamp = FailsafeStamp(
                epoch: Int64(Date().timeIntervalSince1970), action: report.action.wireName,
                exitCode: report.exitCode)
            do {
                try store.writeFailsafeStamp(stamp)
            } catch {
                logger.warning("failsafe stamp not written: \(error)")
            }
        }
        return Int32(report.exitCode)
    }

    private static func probe(json: Bool) -> Int32 {
        let readings = IOKitSensors.readOnce()
        let console = ConsoleUser.current()
        let output = ProbePayload(
            readings: ProbeReadings(readings),
            consoleUser: console.name ?? "none",
            sshSessions: UtmpxSessions().sessions(),
            bootID: readings.bootID,
            ioRegistry: IORegistry.rawValues()
        )
        if json {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                var data = try encoder.encode(output)
                data.append(0x0A)
                FileHandle.standardOutput.write(data)
                return 0
            } catch {
                writeError("could not encode probe output: \(error)")
                return 1
            }
        }
        let percent = readings.batteryPercent.map(String.init) ?? "unknown"
        let temperature = readings.packTemperatureC.map { String(format: "%.2f", $0) } ?? "unknown"
        print("roostd probe")
        print("battery: \(percent)% (AC: \(readings.onAC), charging: \(readings.charging))")
        print("temperature: \(temperature) °C; thermal: \(readings.thermal.rawValue)")
        print("lid: \(readings.lid.rawValue); desk mode: unknown; flag: \(readings.flag.rawValue)")
        print("console user: \(output.consoleUser) (uid \(readings.consoleUID ?? 0))")
        print("boot id: \(readings.bootID ?? "unknown")")
        print("SSH sessions:")
        for session in output.sshSessions {
            print("  \(session.host): \(session.count)")
        }
        print("IORegistry:")
        for key in output.ioRegistry.keys.sorted() {
            print("  \(key): \(output.ioRegistry[key] ?? "")")
        }
        return 0
    }

    private static func printVersion(json: Bool) -> Int32 {
        if json {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                var data = try encoder.encode(VersionPayload(version: version))
                data.append(0x0A)
                FileHandle.standardOutput.write(data)
            } catch {
                writeError("could not encode version output: \(error)")
                return 1
            }
        } else {
            print("roostd \(version)")
        }
        return 0
    }

    private static func usage() -> Int32 {
        writeError(
            "usage: roostd run|failsafe [--force --reason uninstall]|probe [--json]|version [--json]"
        )
        return 2
    }

    private static func writeError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
