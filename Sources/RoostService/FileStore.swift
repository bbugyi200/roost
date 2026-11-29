import Foundation
import RoostCore

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Portable on-disk store: atomic JSON, heartbeat, status line, rotating log, flock.
public struct FileStore: SessionStore, Sendable {
    public var layout: MachineLayout
    public var logRotationBytes: Int

    public init(
        layout: MachineLayout,
        logRotationBytes: Int = RoostService.logRotationBytes
    ) {
        self.layout = layout
        self.logRotationBytes = logRotationBytes
    }

    public init(root: URL, logRotationBytes: Int = RoostService.logRotationBytes) {
        self.init(layout: MachineLayout(root: root), logRotationBytes: logRotationBytes)
    }

    public func ensureDirectories() throws {
        try POSIXFile.ensureDirectory(layout.dbDirectoryURL, mode: MachineLayout.directoryMode)
        try POSIXFile.ensureDirectory(layout.runDirectoryURL, mode: MachineLayout.directoryMode)
    }

    public func loadRecord() throws -> RecordLoad {
        let url = layout.recordURL
        if fileExists(url) {
            if let record = decodeJSON(SessionRecord.self, at: url) {
                return .valid(record)
            }
            let preserved = try preserveCorruptRecord(url)
            return .corrupt(preservedAs: preserved)
        }
        if let existing = newestCorruptBackup() {
            return .corrupt(preservedAs: existing)
        }
        return .missing
    }

    public func saveRecord(_ record: SessionRecord) throws {
        try ensureDirectories()
        let data = try StoreJSON.encoder().encode(record)
        try POSIXFile.atomicWrite(data, to: layout.recordURL, mode: MachineLayout.recordMode)
    }

    public func deleteRecord() throws {
        try POSIXFile.removeIfPresent(layout.recordURL)
        try POSIXFile.syncDirectory(layout.dbDirectoryURL)
    }

    public func writeHeartbeat(_ heartbeat: Heartbeat) throws {
        try ensureDirectories()
        let data = try StoreJSON.encoder().encode(heartbeat)
        try POSIXFile.atomicWrite(data, to: layout.heartbeatURL, mode: MachineLayout.heartbeatMode)
    }

    public func readHeartbeat() throws -> HeartbeatLoad {
        let url = layout.heartbeatURL
        guard fileExists(url) else { return .missing }
        if let heartbeat = decodeJSON(Heartbeat.self, at: url) {
            return .valid(heartbeat)
        }
        return .corrupt
    }

    public func writeStatus(_ line: StatusLine) throws {
        try ensureDirectories()
        let data = Data(line.wire.utf8)
        try POSIXFile.atomicWrite(data, to: layout.statusURL, mode: MachineLayout.statusMode)
    }

    public func readStatus() throws -> StatusLine? {
        let url = layout.statusURL
        guard fileExists(url) else { return nil }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return StatusLine.parse(text)
    }

    /// Records one failsafe pass. Writes only when `/var/run/roost` already
    /// exists, so a pass racing an uninstall never recreates the directory.
    @discardableResult
    public func writeFailsafeStamp(_ stamp: FailsafeStamp) throws -> Bool {
        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(
                atPath: layout.runDirectoryURL.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return false }
        try POSIXFile.atomicWrite(
            Data(stamp.wire.utf8), to: layout.failsafeStampURL,
            mode: MachineLayout.failsafeStampMode)
        return true
    }

    public func readFailsafeStamp() -> FailsafeStamp? {
        guard let text = try? String(contentsOf: layout.failsafeStampURL, encoding: .utf8) else {
            return nil
        }
        return FailsafeStamp.parse(text)
    }

    public func appendLog(_ row: LogRow) throws {
        try ensureDirectories()
        try rotateLogIfNeeded()
        var data = try StoreJSON.encoder().encode(row)
        data.append(0x0A)
        try POSIXFile.append(data, to: layout.logURL, mode: MachineLayout.logMode)
    }

    public func readLog(limit: Int) throws -> [LogRow] {
        let current = parseLogFile(layout.logURL)
        let rotated = parseLogFile(layout.rotatedLogURL)
        let newestFirst = Array(current.reversed()) + Array(rotated.reversed())
        if limit < 0 { return newestFirst }
        return Array(newestFirst.prefix(limit))
    }

    public func updateNewestLog(_ mutate: (inout LogRow) throws -> Void) throws {
        if try updateNewestLog(in: layout.logURL, mutate: mutate) { return }
        _ = try updateNewestLog(in: layout.rotatedLogURL, mutate: mutate)
    }

    private func updateNewestLog(
        in url: URL, mutate: (inout LogRow) throws -> Void
    ) throws -> Bool {
        guard var lines = loadLogLines(url),
            let index = lines.lastIndex(where: { $0.row != nil }),
            var row = lines[index].row
        else { return false }
        try mutate(&row)
        lines[index].row = row
        try rewriteLogFile(url, rows: lines)
        return true
    }

    public func withLock<T>(timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        try ensureDirectories()
        let path = layout.lockURL.path
        let flags = O_RDWR | O_CREAT | O_CLOEXEC
        let fd = path.withCString { open($0, flags, mode_t(MachineLayout.lockMode)) }
        guard fd >= 0 else {
            throw StoreError.io("open lock: \(POSIXFile.errnoMessage())")
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = path.withCString { chmod($0, mode_t(MachineLayout.lockMode)) }

        let deadline = DispatchTime.now() + max(timeout, 0)
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                defer {
                    _ = flock(fd, LOCK_UN)
                    close(fd)
                }
                return try body()
            }
            if timeout <= 0 || DispatchTime.now() >= deadline {
                close(fd)
                throw StoreError.lockTimeout
            }
            usleep(50_000)
        }
    }

    private func rotateLogIfNeeded() throws {
        let size = POSIXFile.fileSize(layout.logURL) ?? 0
        guard size >= logRotationBytes else { return }
        try POSIXFile.removeIfPresent(layout.rotatedLogURL)
        if fileExists(layout.logURL) {
            try POSIXFile.rename(layout.logURL, to: layout.rotatedLogURL)
            try POSIXFile.syncDirectory(layout.dbDirectoryURL)
        }
    }

    private func parseLogFile(_ url: URL) -> [LogRow] {
        loadLogLines(url)?.compactMap(\.row) ?? []
    }

    private struct LogLine {
        var raw: String
        var row: LogRow?
    }

    private func loadLogLines(_ url: URL) -> [LogLine]? {
        guard fileExists(url),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        return text.split(separator: "\n", omittingEmptySubsequences: false).compactMap {
            line in
            let raw = String(line)
            if raw.isEmpty { return nil }
            let row = decodeJSON(LogRow.self, from: Data(raw.utf8))
            return LogLine(raw: raw, row: row)
        }
    }

    private func rewriteLogFile(_ url: URL, rows: [LogLine]) throws {
        var data = Data()
        let encoder = StoreJSON.encoder()
        for line in rows {
            if let row = line.row {
                data.append(try encoder.encode(row))
            } else {
                data.append(contentsOf: line.raw.utf8)
            }
            data.append(0x0A)
        }
        try POSIXFile.atomicWrite(data, to: url, mode: MachineLayout.logMode)
    }

    private func preserveCorruptRecord(_ url: URL) throws -> URL {
        if let existing = newestCorruptBackup() { return existing }
        let epoch = Int(Date().timeIntervalSince1970)
        let preserved = layout.dbDirectoryURL.appendingPathComponent(
            "session.json.corrupt-\(epoch)", isDirectory: false)
        try POSIXFile.copy(url, to: preserved)
        try POSIXFile.applyMode(preserved, mode: MachineLayout.recordMode)
        return preserved
    }

    private func newestCorruptBackup() -> URL? {
        let directory = layout.dbDirectoryURL
        guard
            let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return nil }
        let matches = names.filter { $0.hasPrefix("session.json.corrupt-") }.sorted()
        return matches.last.map {
            directory.appendingPathComponent($0, isDirectory: false)
        }
    }

    private func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decodeJSON(type, from: data)
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? StoreJSON.decoder().decode(type, from: data)
    }
}

enum POSIXFile {
    static func ensureDirectory(_ url: URL, mode: UInt16) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true)
        try applyMode(url, mode: mode)
    }

    static func atomicWrite(_ data: Data, to url: URL, mode: UInt16) throws {
        let directory = url.deletingLastPathComponent()
        try ensureDirectory(directory, mode: MachineLayout.directoryMode)
        let temp = directory.appendingPathComponent(
            ".\(url.lastPathComponent).tmp-\(UUID().uuidString)", isDirectory: false)
        try writeFully(data, to: temp, mode: mode)
        try rename(temp, to: url)
        try syncDirectory(directory)
    }

    static func append(_ data: Data, to url: URL, mode: UInt16) throws {
        let directory = url.deletingLastPathComponent()
        try ensureDirectory(directory, mode: MachineLayout.directoryMode)
        let flags = O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC
        let fd = url.path.withCString { open($0, flags, mode_t(mode)) }
        guard fd >= 0 else {
            throw StoreError.io("open \(url.path): \(errnoMessage())")
        }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        try applyMode(url, mode: mode)
        try writeAll(fd, data)
        guard fsync(fd) == 0 else {
            throw StoreError.io("fsync \(url.path): \(errnoMessage())")
        }
        try syncDirectory(directory)
    }

    static func rename(_ source: URL, to destination: URL) throws {
        let result = source.path.withCString { src in
            destination.path.withCString { dst in
                DarwinOrGlibc.rename(src, dst)
            }
        }
        guard result == 0 else {
            throw StoreError.io("rename \(source.path): \(errnoMessage())")
        }
    }

    static func removeIfPresent(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw StoreError.io("remove \(url.path): \(error.localizedDescription)")
        }
    }

    static func copy(_ source: URL, to destination: URL) throws {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw StoreError.io("copy \(source.path): \(error.localizedDescription)")
        }
    }

    static func applyMode(_ url: URL, mode: UInt16) throws {
        let result = url.path.withCString { chmod($0, mode_t(mode)) }
        guard result == 0 else {
            throw StoreError.io("chmod \(url.path): \(errnoMessage())")
        }
    }

    static func syncDirectory(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let fd = url.path.withCString { open($0, O_RDONLY | O_CLOEXEC) }
        guard fd >= 0 else { return }
        _ = fsync(fd)
        close(fd)
    }

    static func fileSize(_ url: URL) -> Int? {
        guard
            let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
            let size = values.fileSize
        else { return nil }
        return size
    }

    static func errnoMessage() -> String {
        String(cString: strerror(errno))
    }

    private static func writeFully(_ data: Data, to url: URL, mode: UInt16) throws {
        let flags = O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC
        let fd = url.path.withCString { open($0, flags, mode_t(mode)) }
        guard fd >= 0 else {
            throw StoreError.io("open \(url.path): \(errnoMessage())")
        }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        try applyMode(url, mode: mode)
        try writeAll(fd, data)
        guard fsync(fd) == 0 else {
            throw StoreError.io("fsync \(url.path): \(errnoMessage())")
        }
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { buffer in
            var remaining = buffer.count
            var pointer = buffer.baseAddress!.assumingMemoryBound(to: UInt8.self)
            while remaining > 0 {
                let written = DarwinOrGlibc.write(fd, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw StoreError.io("write: \(errnoMessage())")
                }
                remaining -= written
                pointer += written
            }
        }
    }
}

private enum DarwinOrGlibc {
    static func rename(_ src: UnsafePointer<CChar>, _ dst: UnsafePointer<CChar>) -> Int32 {
        #if canImport(Darwin)
            return Darwin.rename(src, dst)
        #else
            return Glibc.rename(src, dst)
        #endif
    }

    static func write(_ fd: Int32, _ pointer: UnsafePointer<UInt8>, _ count: Int) -> Int {
        #if canImport(Darwin)
            return Darwin.write(fd, pointer, count)
        #else
            return Glibc.write(fd, pointer, count)
        #endif
    }
}
