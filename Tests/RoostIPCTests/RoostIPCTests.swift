import Testing

@testable import RoostIPC

struct RoostIPCTests {
    @Test func stubLinks() {
        #expect(RoostIPC.stub)
    }
}
