import Testing

@testable import RoostCLI

struct RoostCLITests {
    @Test func cliRuns() {
        RoostCLI.run()
    }
}
