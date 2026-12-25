import StrictHandles
import Testing

/// The test process runs with strict handle checks, so a handle closed twice raises where the second close happens.
struct StrictHandleTests {
    @Test func strictHandleChecksAreOn() {
        #expect(noodle_strict_handles_state() == 1)
    }
}
