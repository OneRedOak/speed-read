import Foundation
import Testing
@testable import SRCore

@Suite struct EngineKeepAliveTests {
    private func freshStore() throws -> (SettingsStore, () -> Void) {
        let suite = "sr-keepalive-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (SettingsStore(defaults: defaults), { defaults.removePersistentDomain(forName: suite) })
    }

    /// Five minutes made roughly a third of local reads wait for a reload.
    @Test func theEngineStaysLoadedForAnHourByDefault() throws {
        let (store, cleanup) = try freshStore()
        defer { cleanup() }
        #expect(store.engineKeepAlive == .oneHour)
        #expect(store.engineKeepAlive.idleTimeoutSeconds == 3_600)
    }

    @Test func theChoiceIsRemembered() throws {
        let (store, cleanup) = try freshStore()
        defer { cleanup() }
        for choice in SettingsStore.EngineKeepAlive.allCases {
            store.engineKeepAlive = choice
            #expect(store.engineKeepAlive == choice)
        }
    }

    /// "While sr is open" is a plain long timeout, not a special value the
    /// daemon would have to understand.
    @Test func timeoutsGrowWithTheChoiceAndStayOrdinaryNumbers() {
        let seconds = SettingsStore.EngineKeepAlive.allCases.map(\.idleTimeoutSeconds)
        #expect(seconds == seconds.sorted())
        #expect(seconds.first == 300)
        #expect(SettingsStore.EngineKeepAlive.whileOpen.idleTimeoutSeconds >= 30 * 24 * 3_600)
        #expect(Set(SettingsStore.EngineKeepAlive.allCases.map(\.label)).count == 3)
    }
}

@Suite struct LogHygieneTests {
    /// A test run must not write events into the user's real usage log.
    @Test func testRunsDoNotWriteToTheUsageLog() {
        #expect(!SRLog.fileLoggingEnabled, "process name: \(ProcessInfo.processInfo.processName)")
    }
}
