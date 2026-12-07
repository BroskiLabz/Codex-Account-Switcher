import Foundation
import Testing
@testable import SwitcherCore

struct AutomaticSwitchTests {
    private func profile(_ name: String) -> AccountProfile {
        AccountProfile(id: UUID(), displayName: name, email: "\(name)@example.test", accountID: name, createdAt: Date())
    }
    private func usage(_ weekly: Int, _ fiveHour: Int? = nil) -> WeeklyUsage {
        WeeklyUsage(remainingPercent: weekly, resetsAt: Date().addingTimeInterval(3600), fiveHourRemainingPercent: fiveHour)
    }

    @Test func thresholdDefaultsToThreeAndLegacySettingsStayOptIn() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(settings.automaticSwitchThreshold == 3)
        #expect(settings.automaticSwitchUsageWindow == .fiveHour)
        #expect(AppSettings.default.automaticSwitchUsageWindow == .fiveHour)
        #expect(!settings.automaticSwitchingEnabled)
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
        let legacy = try JSONDecoder().decode(AppSettings.self,
            from: Data("{\"statusBarUsageWindow\":\"weekly\",\"automaticSwitchingEnabled\":true}".utf8))
        #expect(legacy.automaticSwitchUsageWindow == .fiveHour)
        #expect(legacy.statusBarUsageWindow == .weekly)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(AppSettings.self, from: Data("{\"automaticSwitchThreshold\":0}".utf8))
        }
    }

    @Test(arguments: StatusBarUsageWindow.allCases)
    func selectedWindowRoundTripsIndependentlyOfMenuBar(window: StatusBarUsageWindow) throws {
        let settings = AppSettings(language: .english,
            statusBarUsageWindow: window == .fiveHour ? .weekly : .fiveHour,
            automaticSwitchingEnabled: true, automaticSwitchUsageWindow: window, automaticSwitchThreshold: 99)
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func selectedWindowControlsTriggerAndReplacementRanking() {
        let a = profile("a"), b = profile("b"), c = profile("c")
        let readings = [a.id: usage(90, 2), b.id: usage(100, 1), c.id: usage(80, 60)]
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b, c], activeID: a.id,
            freshUsage: readings, threshold: 3, window: .fiveHour) == c.id)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b, c], activeID: a.id,
            freshUsage: readings, threshold: 3, window: .weekly) == nil)
        let ranking = [a.id: usage(2, 2), b.id: usage(80, 70), c.id: usage(60, 90)]
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b, c], activeID: a.id,
            freshUsage: ranking, threshold: 3, window: .weekly) == b.id)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b, c], activeID: a.id,
            freshUsage: ranking, threshold: 3, window: .fiveHour) == c.id)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: usage(0, 2), b.id: usage(80, 80)], threshold: 3, window: .fiveHour) == b.id)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: usage(2, 0), b.id: usage(80, 80)], threshold: 3, window: .weekly) == b.id)
    }

    @Test func fiveHourAtNinetyNineCanUseAnAccountWhoseWeeklyQuotaIsLower() {
        let a = profile("a"), b = profile("b")
        let readings = [a.id: usage(69, 97), b.id: usage(71, 100)]
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: readings, threshold: 99, window: .fiveHour) == b.id)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: readings, threshold: 99, window: .weekly) == nil)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: usage(2, 90), b.id: usage(100, 1)], threshold: 3, window: .weekly) == b.id)
    }

    @Test func missingSelectedWindowDoesNotFallBackToWeekly() {
        let a = profile("a"), b = profile("b")
        for readings in [[a.id: usage(2), b.id: usage(80, 80)],
                         [a.id: usage(2, 2), b.id: usage(80)]] {
            #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
                freshUsage: readings, threshold: 3, window: .fiveHour) == nil)
            #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
                freshUsage: readings, threshold: 3, window: .weekly) == b.id)
        }
    }

    @Test(arguments: StatusBarUsageWindow.allCases)
    func exactThresholdUnknownAndInvalidReadingsDoNotRotate(window: StatusBarUsageWindow) {
        let a = profile("a"), b = profile("b")
        for readings in [[a.id: usage(3, 3), b.id: usage(99, 99)], [b.id: usage(99, 99)],
                         [a.id: usage(2, 2)], [a.id: usage(2, 2), b.id: usage(101, 90)],
                         [a.id: usage(2, 2), b.id: usage(90, 101)],
                         [a.id: usage(-1, 2), b.id: usage(90, 90)],
                         [a.id: usage(2, -1), b.id: usage(90, 90)],
                         [a.id: usage(2, 2), b.id: usage(0, 99)],
                         [a.id: usage(2, 2), b.id: usage(99, 0)]] {
            #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
                freshUsage: readings, threshold: 3, window: window) == nil)
        }
        for threshold in [0, 100] {
            #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
                freshUsage: [a.id: usage(2, 2), b.id: usage(99, 99)], threshold: threshold, window: window) == nil)
        }
    }

    @Test(arguments: StatusBarUsageWindow.allCases)
    func invalidRawValuesFailClosedEvenInTheUnselectedWindow(window: StatusBarUsageWindow) {
        let a = profile("a"), b = profile("b")
        for invalid in [Double.nan, .infinity, -1, 101] {
            for reading in [WeeklyUsage(remainingPercent: 90, resetsAt: Date(), fiveHourRemainingPercent: 90,
                                        rawRemainingPercent: invalid),
                            WeeklyUsage(remainingPercent: 90, resetsAt: Date(), fiveHourRemainingPercent: 90,
                                        rawFiveHourRemainingPercent: invalid)] {
                #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
                    freshUsage: [a.id: usage(2, 2), b.id: reading], threshold: 3, window: window) == nil)
                #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
                    freshUsage: [a.id: reading, b.id: usage(90, 90)], threshold: 99, window: window) == nil)
            }
        }
    }

    @Test(arguments: StatusBarUsageWindow.allCases)
    func equalCandidatesPreserveTheUsersAccountOrdering(window: StatusBarUsageWindow) {
        let a = profile("a"), b = profile("b"), c = profile("c")
        #expect(AutomaticSwitchPolicy.target(accounts: [a, c, b], activeID: a.id,
            freshUsage: [a.id: usage(2, 2), b.id: usage(80, 80), c.id: usage(80, 80)],
            threshold: 3, window: window) == c.id)
    }

    @Test(arguments: StatusBarUsageWindow.allCases)
    func switchingUsesRawPercentagesRatherThanRoundedLabels(window: StatusBarUsageWindow) throws {
        let a = profile("a"), b = profile("b")
        func reading(_ remaining: Double) throws -> WeeklyUsage {
            try WeeklyUsageNormalizer.normalize([
                RateLimitWindow(usedPercent: 100 - remaining, windowDurationMins: 10_080, resetsAt: 2_000_000_000),
                RateLimitWindow(usedPercent: 100 - remaining, windowDurationMins: 300, resetsAt: 2_000_000_000),
            ])
        }
        let below = try reading(2.9)
        #expect(below.remainingPercent == 3)
        #expect(below.fiveHourRemainingPercent == 3)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: below, b.id: try reading(80)], threshold: 3, window: window) == b.id)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: try reading(3), b.id: try reading(80)], threshold: 3, window: window) == nil)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: try reading(1), b.id: below], threshold: 3, window: window) == nil)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: try reading(1), b.id: try reading(3)], threshold: 3, window: window) == b.id)
        let roundTrip = try JSONDecoder().decode(WeeklyUsage.self, from: JSONEncoder().encode(below))
        #expect(roundTrip.rawRemainingPercent == below.rawRemainingPercent)
        #expect(roundTrip.rawFiveHourRemainingPercent == below.rawFiveHourRemainingPercent)
    }

    @Test func liveSwitchVerifiesMemoryBeforePersistingAndReleasesTheBarrier() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.clean() }
        let runtime = RecordingRuntime()
        try await SeamlessSwitchService(store: fixture.store, runtime: runtime).switchAccount(to: fixture.b.id)
        #expect(await runtime.calls == ["prepare", "select:b", "release"])
        #expect(try await fixture.store.loadRegistry().activeAccountID == fixture.b.id)
        #expect(try CredentialIdentity.read(from: fixture.active)?.accountID == "b")
    }

    @Test func failedMemorySwitchRestoresTheOriginalAccountBeforeReleasingTasks() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.clean() }
        let runtime = RecordingRuntime(failOn: "b")
        await #expect(throws: CodexClientError.self) {
            try await SeamlessSwitchService(store: fixture.store, runtime: runtime).switchAccount(to: fixture.b.id)
        }
        #expect(await runtime.calls == ["prepare", "select:b", "select:a", "release"])
        #expect(try await fixture.store.loadRegistry().activeAccountID == fixture.a.id)
        #expect(try CredentialIdentity.read(from: fixture.active)?.accountID == "a")
    }

    @Test func unavailableBridgeCannotReplaceCredentialsOrCloseDesktop() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.clean() }
        let runtime = RecordingRuntime(failPrepare: true)
        await #expect(throws: CodexClientError.self) {
            try await SeamlessSwitchService(store: fixture.store, runtime: runtime).switchAccount(to: fixture.b.id)
        }
        #expect(await runtime.calls == ["prepare", "release"])
        #expect(try CredentialIdentity.read(from: fixture.active)?.accountID == "a")
    }

    @Test @MainActor func controllerPersistsSelectedWindowAndSwitchesAfterAFreshQuotaRead() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.clean() }
        let runtime = RecordingRuntime()
        let controller = AccountController(store: fixture.store, codex: HandoffQuotaClient(),
            switchService: SeamlessSwitchService(store: fixture.store, runtime: runtime))
        await controller.start()
        controller.setRuntimeIdentityConfirmed(true)
        await controller.setAutomaticSwitchingEnabled(true)
        await controller.waitForWeeklyUsageRefresh()
        #expect(controller.settings.automaticSwitchUsageWindow == .fiveHour)
        #expect(controller.activeAccountID == fixture.a.id)
        #expect(await runtime.calls.isEmpty)
        try await controller.setAutomaticSwitchUsageWindow(.weekly)
        let reopened = AccountStore(baseURL: fixture.root.appending(path: "store"), activeHomeURL: fixture.active)
        #expect(try await reopened.loadSettings().automaticSwitchUsageWindow == .weekly)
        #expect(try await reopened.loadSettings().statusBarUsageWindow == .fiveHour)
        await controller.waitForWeeklyUsageRefresh()
        for _ in 0..<100 {
            if controller.activeAccountID == fixture.b.id { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.activeAccountID == fixture.b.id)
        #expect(await runtime.calls == ["prepare", "select:b", "release"])
        await controller.waitForWeeklyUsageRefresh()
    }

    @Test @MainActor func savedPreferenceCannotEnableAutomationWithoutRuntimeConfirmation() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.clean() }
        let runtime = RecordingRuntime()
        let controller = AccountController(store: fixture.store, codex: HandoffQuotaClient(),
            switchService: SeamlessSwitchService(store: fixture.store, runtime: runtime))
        await controller.start()
        try await controller.setAutomaticSwitchUsageWindow(.weekly)
        await controller.setAutomaticSwitchingEnabled(true)
        await controller.waitForWeeklyUsageRefresh()
        #expect(controller.settings.automaticSwitchingEnabled)
        #expect(!controller.runtimeIdentityConfirmed)
        #expect(controller.activeAccountID == fixture.a.id)
        #expect(await runtime.calls.isEmpty)
    }

    @Test @MainActor func failedRollbackStaysUnconfirmedAfterFileIdentityRefresh() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.clean() }
        let runtime = RecordingRuntime(failBothSelections: true)
        let controller = AccountController(store: fixture.store, codex: HandoffQuotaClient(),
            switchService: SeamlessSwitchService(store: fixture.store, runtime: runtime))
        await controller.start()
        controller.setRuntimeIdentityConfirmed(true)
        await controller.switchAccount(to: fixture.b.id)
        await controller.waitForWeeklyUsageRefresh()
        #expect(!controller.runtimeIdentityConfirmed)
        #expect(!controller.activeIdentityConfirmed)
        #expect(controller.visibleError != nil)
        #expect(await runtime.calls == ["prepare", "select:b", "select:a"])
        controller.refreshWeeklyUsage()
        await controller.waitForWeeklyUsageRefresh()
        #expect(!controller.activeIdentityConfirmed)
    }
}

private struct HandoffQuotaClient: AccountClient {
    func readIdentity(profileHome: URL) async throws -> AccountIdentity {
        guard let value = try CredentialIdentity.read(from: profileHome) else { throw CodexClientError.identityUnavailable }
        return value
    }
    func readWeeklyUsage(profileHome: URL) async throws -> WeeklyUsage {
        let identity = try await readIdentity(profileHome: profileHome)
        return WeeklyUsage(remainingPercent: identity.accountID == "a" ? 2 : 80,
            resetsAt: Date().addingTimeInterval(3600), fiveHourRemainingPercent: 90)
    }
    func login(profileHome: URL) async throws -> AccountIdentity { throw CodexClientError.loginFailed("Synthetic test") }
    func consumeResetCredit(profileHome: URL, creditID: String, idempotencyKey: String) async throws -> ResetCreditOutcome {
        Issue.record("Automatic switching must not consume reset credits.")
        return .noCredit
    }
}

private actor RecordingRuntime: RuntimeAccountSwitching {
    var calls: [String] = []
    let failOn: String?
    let failPrepare: Bool
    let failBothSelections: Bool
    init(failOn: String? = nil, failPrepare: Bool = false, failBothSelections: Bool = false) {
        self.failOn = failOn; self.failPrepare = failPrepare
        self.failBothSelections = failBothSelections
    }
    func prepare(profileHome: URL) throws {
        calls.append("prepare")
        if failPrepare { throw CodexClientError.connectionClosed }
    }
    func select(profileHome: URL, expectedAccountID: String) throws {
        calls.append("select:\(expectedAccountID)")
        if expectedAccountID == failOn || failBothSelections { throw CodexClientError.identityUnavailable }
    }
    func release() { calls.append("release") }
}

private struct HandoffFixture {
    let root: URL
    let active: URL
    let store: AccountStore
    let a: AccountProfile
    let b: AccountProfile
    init() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "handoff-test-\(UUID())")
        active = root.appending(path: "active")
        try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
        store = AccountStore(baseURL: root.appending(path: "store"), activeHomeURL: active)
        try TestAuthFixture.authJSON(accountID: "a", email: "a@example.test", accessToken: "synthetic-a")
            .write(to: active.appending(path: "auth.json"))
        a = try #require(try await store.syncActiveCredential().accounts.first)
        b = AccountProfile(id: UUID(), displayName: "b", email: "b@example.test", accountID: "b", createdAt: Date())
        let home = try await store.createProfileDirectory(id: b.id)
        try TestAuthFixture.authJSON(accountID: "b", email: "b@example.test", accessToken: "synthetic-b")
            .write(to: home.appending(path: "auth.json"))
        try await store.addProfile(b)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}
