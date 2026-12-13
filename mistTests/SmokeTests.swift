import Testing
@testable import mist

/// Confirms the test target builds against the app module. Real Core tests arrive in M1.
struct SmokeTests {
    @Test func appModuleLoads() {
        _ = ContentView()
    }
}
