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
        #expect(!settings.automaticSwitchingEnabled)
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(AppSettings.self, from: Data("{\"automaticSwitchThreshold\":0}".utf8))
        }
    }

    @Test func eitherQuotaWindowCanTriggerAndBothWindowsConstrainTheReplacement() {
        let a = profile("a"), b = profile("b"), c = profile("c")
        let readings = [a.id: usage(90, 2), b.id: usage(100, 1), c.id: usage(80, 60)]
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b, c], activeID: a.id, freshUsage: readings, threshold: 3) == c.id)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b, c], activeID: a.id,
            freshUsage: [a.id: usage(2, 90), b.id: usage(80, 70), c.id: usage(60, 90)], threshold: 3) == b.id)
    }

    @Test func exactThresholdUnknownAndInvalidReadingsDoNotRotate() {
        let a = profile("a"), b = profile("b")
        for readings in [[a.id: usage(3), b.id: usage(99)], [b.id: usage(99)],
                         [a.id: usage(2)], [a.id: usage(2), b.id: usage(101)],
                         [a.id: usage(-1), b.id: usage(90)]] {
            #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id, freshUsage: readings, threshold: 3) == nil)
        }
    }

    @Test func equalCandidatesPreserveTheUsersAccountOrdering() {
        let a = profile("a"), b = profile("b"), c = profile("c")
        #expect(AutomaticSwitchPolicy.target(accounts: [a, c, b], activeID: a.id,
            freshUsage: [a.id: usage(2), b.id: usage(80), c.id: usage(80)], threshold: 3) == c.id)
    }

    @Test func switchingUsesRawPercentagesRatherThanRoundedLabels() throws {
        let a = profile("a"), b = profile("b")
        func reading(_ remaining: Double) throws -> WeeklyUsage {
            try WeeklyUsageNormalizer.normalize([
                RateLimitWindow(usedPercent: 100 - remaining, windowDurationMins: 10_080, resetsAt: 2_000_000_000),
            ])
        }
        let below = try reading(2.9)
        #expect(below.remainingPercent == 3)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: below, b.id: try reading(80)], threshold: 3) == b.id)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: try reading(3), b.id: try reading(80)], threshold: 3) == nil)
        #expect(AutomaticSwitchPolicy.target(accounts: [a, b], activeID: a.id,
            freshUsage: [a.id: try reading(1), b.id: below], threshold: 3) == nil)
        let roundTrip = try JSONDecoder().decode(WeeklyUsage.self, from: JSONEncoder().encode(below))
        #expect(roundTrip.rawRemainingPercent == below.rawRemainingPercent)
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

    @Test @MainActor func controllerAutomaticallySwitchesAfterAFreshQuotaRead() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.clean() }
        let runtime = RecordingRuntime()
        let controller = AccountController(store: fixture.store, codex: HandoffQuotaClient(),
            switchService: SeamlessSwitchService(store: fixture.store, runtime: runtime))
        await controller.start()
        controller.setRuntimeIdentityConfirmed(true)
        await controller.setAutomaticSwitchingEnabled(true)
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
        #expect(await runtime.calls == ["prepare", "select:b", "select:a", "release"])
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
