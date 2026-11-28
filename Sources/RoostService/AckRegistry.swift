import Foundation

/// Tracks ackable event ids across connections. `acknowledge` runs outside the
/// serialized op queue, so an end transaction waiting on `waitForAck` can never
/// deadlock against an arriving ack.
public final class AckRegistry: AckWaiter, @unchecked Sendable {
    private let condition = NSCondition()
    private var signaled: Set<String> = []

    public init() {}

    public func waitForAck(eventID: String, timeout: TimeInterval) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        if signaled.remove(eventID) != nil { return true }
        let deadline = Date().addingTimeInterval(max(0, timeout))
        while true {
            if signaled.remove(eventID) != nil { return true }
            if !condition.wait(until: deadline) {
                return signaled.remove(eventID) != nil
            }
        }
    }

    public func acknowledge(_ eventID: String) {
        condition.lock()
        signaled.insert(eventID)
        condition.broadcast()
        condition.unlock()
    }
}
