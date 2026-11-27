import Testing

@testable import RoostCore

struct RoostCoreTests {
    @Test func stubLinks() {
        #expect(RoostCore.stub)
    }
}
