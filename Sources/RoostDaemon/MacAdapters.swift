import CoreFoundation
import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import RoostCore
import RoostIPC
import RoostService
import SystemConfiguration
import os

private enum AdapterError: Error, CustomStringConvertible {
    case commandTimedOut(String)
    case commandFailed(String, Int32)

    var description: String {
        switch self {
        case .commandTimedOut(let command): "Command timed out: \(command)"
        case .commandFailed(let command, let status):
            "Command failed (\(status)): \(command)"
        }
    }
}

private enum FixedCommand {
    static func run(
        _ path: String,
        arguments: [String],
        timeout: TimeInterval = 5
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        guard exited.wait(timeout: .now() + max(timeout, 0)) == .success else {
            if process.isRunning { process.terminate() }
            if exited.wait(timeout: .now() + 1) != .success, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 1)
            }
            throw AdapterError.commandTimedOut(([path] + arguments).joined(separator: " "))
        }
        guard process.terminationStatus == 0 else {
            throw AdapterError.commandFailed(
                ([path] + arguments).joined(separator: " "), process.terminationStatus)
        }
    }
}

enum IORegistry {
    static func property(serviceClass: String, key: String) -> Any? {
        guard let matching = IOServiceMatching(serviceClass) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard
            let value = IORegistryEntryCreateCFProperty(
                service, key as CFString, kCFAllocatorDefault, 0)
        else { return nil }
        return value.takeRetainedValue()
    }

    static func boolean(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            switch string.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    static func string(_ value: Any) -> String {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "true" : "false"
        }
        return String(describing: value)
    }

    static func flagState() -> FlagState {
        guard let value = property(serviceClass: "IOPMrootDomain", key: "SleepDisabled"),
            let enabled = boolean(value)
        else { return .unknown }
        return enabled ? .on : .off
    }

    static func bootID() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var bytes = [CChar](repeating: 0, count: size)
        let result = bytes.withUnsafeMutableBufferPointer { buffer in
            sysctlbyname("kern.bootsessionuuid", buffer.baseAddress, &size, nil, 0)
        }
        guard result == 0 else { return nil }
        return String(cString: bytes)
    }

    static func rawValues() -> [String: String] {
        var result: [String: String] = [:]
        for key in [
            "SleepDisabled", "AppleClamshellState", "AppleClamshellCausesSleep", "SleepWakeUUID",
        ] {
            if let value = property(serviceClass: "IOPMrootDomain", key: key) {
                result[key] = string(value)
            }
        }
        for key in ["Temperature", "CurrentCapacity", "MaxCapacity", "IsCharging"] {
            if let value = property(serviceClass: "AppleSmartBattery", key: key) {
                result["AppleSmartBattery.\(key)"] = string(value)
            }
        }
        return result
    }
}

enum ConsoleUser {
    static func current() -> (name: String?, uid: UInt32) {
        var uid = uid_t(0)
        var gid = gid_t(0)
        let copiedName = SCDynamicStoreCopyConsoleUser(nil, &uid, &gid) as String?
        guard let copiedName, !copiedName.isEmpty, copiedName != "loginwindow" else {
            return (copiedName == "loginwindow" ? "loginwindow" : nil, 0)
        }
        return (copiedName, UInt32(uid))
    }
}

/// Reads battery, thermal, boot, console-user, and IOPMrootDomain state. IOKit
/// and IOPS notifications are delivered on a dedicated run-loop thread; a
/// five-second poll remains as a backstop for the clamshell property.
public final class IOKitSensors: SensorSource, @unchecked Sendable {
    private let lock = NSLock()
    private var changeHandler: (@Sendable () -> Void)?
    private var thread: Thread?
    private let ready = DispatchSemaphore(value: 0)

    public init() {
        let thread = Thread { [weak self] in self?.runLoopMain() }
        thread.name = "com.bbugyi.roost.sensors"
        self.thread = thread
        thread.start()
        _ = ready.wait(timeout: .now() + 1)
    }

    public func read() -> Readings {
        Self.readOnce()
    }

    public static func readOnce() -> Readings {
        let power = Self.powerReadings()
        let temperature =
            (IORegistry.property(
                serviceClass: "AppleSmartBattery", key: "Temperature") as? NSNumber)
            .map { $0.doubleValue / 100 }
        let lid: LidState
        if let closed = IORegistry.boolean(
            IORegistry.property(serviceClass: "IOPMrootDomain", key: "AppleClamshellState"))
        {
            lid = closed ? .closed : .open
        } else {
            lid = .unknown
        }
        let thermal: ThermalState
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .unknown
        }
        let console = ConsoleUser.current()
        return Readings(
            batteryPercent: power.percent,
            onAC: power.onAC,
            charging: power.charging,
            packTemperatureC: temperature,
            lid: lid,
            thermal: thermal,
            deskMode: nil,
            flag: IORegistry.flagState(),
            consoleUID: console.uid,
            bootID: IORegistry.bootID()
        )
    }

    public func setOnChange(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        changeHandler = handler
        lock.unlock()
    }

    fileprivate func signalChange() {
        lock.lock()
        let handler = changeHandler
        lock.unlock()
        handler?()
    }

    private func runLoopMain() {
        let runLoop = CFRunLoopGetCurrent()
        if let source = IOPSNotificationCreateRunLoopSource(
            roostPowerSourceChanged,
            Unmanaged
                .passUnretained(self).toOpaque())
        {
            CFRunLoopAddSource(runLoop, source.takeRetainedValue(), .defaultMode)
        }

        var lidPort: IONotificationPortRef?
        if let port = IONotificationPortCreate(kIOMainPortDefault) {
            lidPort = port
            if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
                CFRunLoopAddSource(runLoop, source, .defaultMode)
            }
            if let matching = IOServiceMatching("IOPMrootDomain") {
                let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
                if service != IO_OBJECT_NULL {
                    var notifier = IO_OBJECT_NULL
                    _ = IOServiceAddInterestNotification(
                        port, service, kIOGeneralInterest, roostLidChanged,
                        Unmanaged.passUnretained(self).toOpaque(), &notifier)
                    _ = IOObjectRelease(service)
                    if notifier != IO_OBJECT_NULL { _ = IOObjectRelease(notifier) }
                }
            }
        }

        let thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.signalChange()
        }
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + 5,
            5,
            0,
            0
        ) { [weak self] _ in
            self?.signalChange()
        }
        CFRunLoopAddTimer(runLoop, timer, .defaultMode)
        ready.signal()
        CFRunLoopRun()
        NotificationCenter.default.removeObserver(thermalObserver)
        if let lidPort { IONotificationPortDestroy(lidPort) }
    }

    private static func powerReadings() -> (percent: Int?, onAC: Bool, charging: Bool) {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as? [CFTypeRef] ?? []
        for source in sources {
            guard
                let unmanagedDescription = IOPSGetPowerSourceDescription(info, source),
                let description = unmanagedDescription.takeUnretainedValue() as? [String: Any],
                (description[kIOPSTypeKey as String] as? String)
                    == (kIOPSInternalBatteryType as String)
            else { continue }
            let current = (description[kIOPSCurrentCapacityKey as String] as? NSNumber)?.doubleValue
            let maximum = (description[kIOPSMaxCapacityKey as String] as? NSNumber)?.doubleValue
            let percent: Int?
            if let current, let maximum, maximum > 0 {
                percent = Int((current / maximum * 100).rounded())
            } else {
                percent = nil
            }
            let sourceState = description[kIOPSPowerSourceStateKey as String] as? String
            let onAC = sourceState == (kIOPSACPowerValue as String)
            let charging =
                (description[kIOPSIsChargingKey as String] as? NSNumber)?.boolValue ?? false
            return (percent, onAC, charging)
        }
        // VMs and desktops without an internal battery are treated as on AC.
        return (nil, true, false)
    }
}

private func roostPowerSourceChanged(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    Unmanaged<IOKitSensors>.fromOpaque(context).takeUnretainedValue().signalChange()
}

private func roostLidChanged(
    _ context: UnsafeMutableRawPointer?,
    _ service: io_service_t,
    _ messageType: natural_t,
    _ messageArgument: UnsafeMutableRawPointer?
) {
    _ = service
    _ = messageType
    _ = messageArgument
    guard let context else { return }
    Unmanaged<IOKitSensors>.fromOpaque(context).takeUnretainedValue().signalChange()
}

/// `pmset` is invoked with fixed argv, an empty environment, and a hard timeout.
public struct PmsetFlag: FlagBackend, Sendable {
    public init() {}

    public func write(_ on: Bool) throws {
        try FixedCommand.run("/usr/bin/pmset", arguments: ["-a", "disablesleep", on ? "1" : "0"])
    }

    public func read() -> FlagState { IORegistry.flagState() }
}

public final class IOPMSleep: SleepBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var willSleepHandler: (@Sendable () -> Void)?
    private var poweredOnHandler: (@Sendable () -> Void)?
    private var thread: Thread?
    private let ready = DispatchSemaphore(value: 0)
    private var rootPort: io_connect_t = 0

    public init() {
        let thread = Thread { [weak self] in self?.powerRunLoopMain() }
        thread.name = "com.bbugyi.roost.power-events"
        self.thread = thread
        thread.start()
        _ = ready.wait(timeout: .now() + 1)
    }

    public func requestSleep() throws {
        let connection = IOPMFindPowerManagement(kIOMainPortDefault)
        guard connection != 0 else {
            try FixedCommand.run("/usr/bin/pmset", arguments: ["sleepnow"])
            return
        }
        defer { _ = IOServiceClose(connection) }
        let result = IOPMSleepSystem(connection)
        guard result != kIOReturnSuccess else { return }
        try FixedCommand.run("/usr/bin/pmset", arguments: ["sleepnow"])
    }

    public func sleepWakeUUID() -> String? {
        IORegistry.property(serviceClass: "IOPMrootDomain", key: "SleepWakeUUID") as? String
    }

    public func setOnWillSleep(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        willSleepHandler = handler
        lock.unlock()
    }

    public func setOnHasPoweredOn(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        poweredOnHandler = handler
        lock.unlock()
    }

    fileprivate func receivePowerMessage(_ message: natural_t, argument: UnsafeMutableRawPointer?) {
        let port: io_connect_t
        let willSleep: (@Sendable () -> Void)?
        let poweredOn: (@Sendable () -> Void)?
        lock.lock()
        port = rootPort
        willSleep = willSleepHandler
        poweredOn = poweredOnHandler
        lock.unlock()

        if message == IOKitPowerMessage.canSystemSleep, let argument {
            _ = IOAllowPowerChange(port, Int(bitPattern: argument))
        } else if message == IOKitPowerMessage.systemWillSleep {
            if let argument { _ = IOAllowPowerChange(port, Int(bitPattern: argument)) }
            willSleep?()
        } else if message == IOKitPowerMessage.systemHasPoweredOn {
            poweredOn?()
        }
    }

    private func powerRunLoopMain() {
        var notificationPort: IONotificationPortRef?
        var notifier = IO_OBJECT_NULL
        let connection = IORegisterForSystemPower(
            Unmanaged.passUnretained(self).toOpaque(),
            &notificationPort,
            roostPowerMessage,
            &notifier
        )
        lock.lock()
        rootPort = connection
        lock.unlock()
        if connection != 0, let notificationPort,
            let source = IONotificationPortGetRunLoopSource(notificationPort)?.takeUnretainedValue()
        {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        }
        ready.signal()
        CFRunLoopRun()
        if connection != 0 {
            IODeregisterForSystemPower(&notifier)
            _ = IOServiceClose(connection)
        }
        if let notificationPort { IONotificationPortDestroy(notificationPort) }
    }
}

/// `IOMessage.h` exposes these macros through an expansion Swift cannot import.
private enum IOKitPowerMessage {
    static let canSystemSleep = natural_t(0xE000_0270)
    static let systemWillSleep = natural_t(0xE000_0280)
    static let systemHasPoweredOn = natural_t(0xE000_0300)
}

private func roostPowerMessage(
    _ context: UnsafeMutableRawPointer?,
    _ service: io_service_t,
    _ messageType: natural_t,
    _ messageArgument: UnsafeMutableRawPointer?
) {
    _ = service
    guard let context else { return }
    Unmanaged<IOPMSleep>.fromOpaque(context).takeUnretainedValue().receivePowerMessage(
        messageType, argument: messageArgument)
}

public struct PmsetDisplaySleeper: DisplaySleeper, Sendable {
    public init() {}
    public func displaySleepNow() {
        try? FixedCommand.run("/usr/bin/pmset", arguments: ["displaysleepnow"])
    }
}

public struct OsascriptNotifier: FallbackNotifier, Sendable {
    public init() {}

    public func post(title: String, body: String, uid: UInt32) {
        let console = ConsoleUser.current()
        guard uid != 0, console.uid == uid else { return }
        let script = Self.script(title: title, body: body)
        try? FixedCommand.run(
            "/bin/launchctl",
            arguments: ["asuser", String(uid), "/usr/bin/osascript", "-e", script],
            timeout: 10
        )
    }

    static func script(title: String, body: String) -> String {
        "display notification \"\(escape(body))\" with title \"\(escape(title))\""
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}

public struct LaunchctlControl: ServiceControl, Sendable {
    private let logger: any ServiceLogger

    public init(logger: any ServiceLogger = NullServiceLogger()) {
        self.logger = logger
    }

    public func killDaemon() {
        run(["kill", "SIGKILL", "system/\(MachineLayout.roostdLabel)"], action: "kill")
    }

    public func kickstartDaemon() {
        run(["kickstart", "-k", "system/\(MachineLayout.roostdLabel)"], action: "kickstart")
    }

    private func run(_ arguments: [String], action: String) {
        do {
            try FixedCommand.run("/bin/launchctl", arguments: arguments)
        } catch {
            logger.warning("launchctl \(action) failed: \(error)")
        }
    }
}

public struct UtmpxSessions: SSHSessionSource, Sendable {
    private let resolver: any HostResolver
    private static let sharedLock = UtmpxLock()

    public init(resolver: any HostResolver = SystemHostResolver()) {
        self.resolver = resolver
    }

    public func sessions() -> [SSHSessionSnapshot] {
        Self.sharedLock.lock.lock()
        defer { Self.sharedLock.lock.unlock() }
        setutxent()
        defer { endutxent() }
        var counts: [String: Int] = [:]
        while let entry = getutxent() {
            guard Int32(entry.pointee.ut_type) == Int32(USER_PROCESS) else { continue }
            let remoteHost = Self.string(from: entry.pointee.ut_host)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remoteHost.isEmpty else { continue }
            let host = resolver.resolve(remoteHost)
            counts[host, default: 0] += 1
        }
        return counts.keys.sorted().map { SSHSessionSnapshot(host: $0, count: counts[$0] ?? 0) }
    }

    private static func string<T>(from field: T) -> String {
        withUnsafeBytes(of: field) { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[..<count], as: UTF8.self)
        }
    }
}

private final class UtmpxLock: @unchecked Sendable {
    let lock = NSLock()
}

private final class HostLookupResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ value: String?) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

public struct SystemHostResolver: HostResolver, Sendable {
    public init() {}

    public func resolve(_ ip: String) -> String {
        let finished = DispatchSemaphore(value: 0)
        let result = HostLookupResult()
        DispatchQueue.global(qos: .utility).async {
            result.set(Self.reverseLookup(ip))
            finished.signal()
        }
        guard finished.wait(timeout: .now() + 0.3) == .success,
            let hostname = result.get(), !hostname.isEmpty
        else { return ip }
        return String(hostname.split(separator: ".", maxSplits: 1).first ?? Substring(hostname))
    }

    private static func reverseLookup(_ ip: String) -> String? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_flags = AI_NUMERICHOST
        var addressInfo: UnsafeMutablePointer<addrinfo>?
        let lookup = ip.withCString { getaddrinfo($0, nil, &hints, &addressInfo) }
        guard lookup == 0, let addressInfo else { return nil }
        defer { freeaddrinfo(addressInfo) }
        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = hostname.withUnsafeMutableBufferPointer { buffer in
            getnameinfo(
                addressInfo.pointee.ai_addr,
                addressInfo.pointee.ai_addrlen,
                buffer.baseAddress,
                socklen_t(buffer.count),
                nil,
                0,
                NI_NAMEREQD
            )
        }
        guard result == 0 else { return nil }
        return String(cString: hostname)
    }
}

public struct SocketDaemonStatusProbe: DaemonStatusProbe, Sendable {
    private let path: String

    public init(path: String = MachineLayout.production.socketURL.path) {
        self.path = path
    }

    public func isResponsive(timeout: TimeInterval) -> Bool {
        do {
            let connectTimeout = min(max(timeout / 2, 0.01), 1)
            let readTimeout = max(timeout - connectTimeout, 0.01)
            let response = try UnixSocketClient(
                connectTimeout: connectTimeout, readTimeout: readTimeout
            ).exchange(Request(operation: .status), at: path).first
            return response != nil
        } catch {
            return false
        }
    }
}

public struct OSServiceLogger: ServiceLogger, Sendable {
    private let logger = Logger(subsystem: "com.bbugyi.roost", category: "roostd")

    public init() {}
    public func debug(_ message: String) { logger.debug("\(message, privacy: .public)") }
    public func info(_ message: String) { logger.info("\(message, privacy: .public)") }
    public func warning(_ message: String) { logger.warning("\(message, privacy: .public)") }
    public func error(_ message: String) { logger.error("\(message, privacy: .public)") }
}
