import Testing

@testable import RoostService

struct RoostServiceTests {
    @Test func stubLinks() {
        #expect(RoostService.stub)
    }
}
