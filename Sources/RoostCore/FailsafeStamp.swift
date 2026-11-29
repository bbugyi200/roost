import Foundation

/// One line roostd failsafe writes to `/var/run/roost/failsafe` after every
/// scheduled pass, so `roost doctor` can tell that the job really runs.
/// Grammar: `<epoch_seconds> <action> <exit_code>`.
public struct FailsafeStamp: Equatable, Sendable {
    public var epoch: Int64
    public var action: String
    public var exitCode: Int

    public init(epoch: Int64, action: String, exitCode: Int) {
        self.epoch = epoch
        self.action = action
        self.exitCode = exitCode
    }

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(epoch)) }

    public var wire: String { "\(epoch) \(action) \(exitCode)\n" }

    public static func parse(_ text: String) -> FailsafeStamp? {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count == 3, let epoch = Int64(fields[0]), let exitCode = Int(fields[2]),
            fields[1].allSatisfy({ $0.isLetter || $0 == "_" })
        else { return nil }
        return FailsafeStamp(epoch: epoch, action: String(fields[1]), exitCode: exitCode)
    }
}
