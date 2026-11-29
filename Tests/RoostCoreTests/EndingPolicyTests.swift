import Foundation
import RoostCore
import Testing

struct EndingPolicyTests {
    @Test func budgetsAndHookSkipsFollowTheReason() {
        #expect(EndingPolicy.notifyAckBudget == 1)
        #expect(EndingPolicy.endingAckBudget == 8)
        #expect(EndingPolicy.hookTimeout == 5)
        #expect(EndingPolicy.endingAckBudget > EndingPolicy.hookTimeout)
        for code in ["deadline", "battery_floor", "stopped", "logout", "uninstall", nil] {
            #expect(EndingPolicy.ackBudget(reasonCode: code) == 8)
            #expect(EndingPolicy.runsHooks(reasonCode: code))
        }
        for code in ["thermal_critical", "shutdown", "failsafe_recovery"] {
            #expect(EndingPolicy.ackBudget(reasonCode: code) == 1)
            #expect(!EndingPolicy.runsHooks(reasonCode: code))
        }
    }

    @Test func failsafeStampRoundTripsAndRejectsJunk() {
        let stamp = FailsafeStamp(epoch: 1_795_977_658, action: "no_record", exitCode: 0)
        #expect(stamp.wire == "1795977658 no_record 0\n")
        #expect(FailsafeStamp.parse(stamp.wire) == stamp)
        #expect(FailsafeStamp.parse("1795977658 flag_unknown 1")?.exitCode == 1)
        #expect(FailsafeStamp.parse("") == nil)
        #expect(FailsafeStamp.parse("soon no_record 0") == nil)
        #expect(FailsafeStamp.parse("1 two words 0") == nil)
        #expect(FailsafeStamp.parse("1 bad-action 0") == nil)
        let layout = MachineLayout(rootPath: "/tmp/x")
        #expect(layout.failsafeStampURL.path == "/tmp/x/var/run/roost/failsafe")
    }
}
