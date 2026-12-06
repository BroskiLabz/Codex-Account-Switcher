import Foundation
import Testing
@testable import SwitcherCore

struct CredentialIntegrityTests {
    @Test(arguments: [false, true])
    func aRenewedSavedCredentialIsNotDowngradedAcrossRestart(saveOnly: Bool) async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let newer = try fixture.credential("a", token: "renewed-a")
        try newer.write(to: fixture.savedA)
        let reopened = AccountStore(baseURL: fixture.base, activeHomeURL: fixture.active)
        if saveOnly { try await reopened.saveCurrentCredential() }
        else { _ = try await reopened.syncActiveCredential() }
        #expect(try Data(contentsOf: fixture.savedA) == newer)
        #expect(try Data(contentsOf: fixture.live) == newer)
        let generations = fixture.base.appending(path: "credential-generations.json")
        #expect(try !String(contentsOf: generations, encoding: .utf8).contains("renewed-a"))
        #expect(try FileManager.default.attributesOfItem(atPath: generations.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func conflictingUnorderedCredentialsArePreserved() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let live = try fixture.credential("a", token: "changed-live")
        let saved = try fixture.credential("a", token: "changed-saved")
        try live.write(to: fixture.live)
        try saved.write(to: fixture.savedA)
        await #expect(throws: AccountStoreError.credentialConflict) { try await fixture.store.syncActiveCredential() }
        #expect(try Data(contentsOf: fixture.live) == live)
        #expect(try Data(contentsOf: fixture.savedA) == saved)
    }

    @Test func malformedSavedCredentialCannotReplaceTheActiveLogin() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let active = try Data(contentsOf: fixture.live)
        let malformed = Data(#"{"tokens":{}}"#.utf8)
        try malformed.write(to: fixture.savedA)
        await #expect(throws: AccountStoreError.activeCredentialMismatch) { try await fixture.store.syncActiveCredential() }
        #expect(try Data(contentsOf: fixture.live) == active)
        #expect(try Data(contentsOf: fixture.savedA) == malformed)
    }

    @Test func olderLiveTimestampCannotDowngradeTheLastSynchronizedGeneration() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let newer = try fixture.credential("a", token: "newer", refreshed: "2026-12-01T02:00:00Z")
        try newer.write(to: fixture.live)
        _ = try await fixture.store.syncActiveCredential()
        try fixture.credential("a", token: "older", refreshed: "2026-12-01T01:00:00Z").write(to: fixture.live)
        _ = try await fixture.store.syncActiveCredential()
        #expect(try Data(contentsOf: fixture.live) == newer)
        #expect(try Data(contentsOf: fixture.savedA) == newer)
    }

    @Test func legacyDivergenceUsesRefreshGenerationAndRejectsAmbiguity() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        try FileManager.default.removeItem(at: fixture.base.appending(path: "credential-generations.json"))
        let live = try fixture.credential("a", token: "older", refreshed: "2026-12-01T01:00:00Z")
        let saved = try fixture.credential("a", token: "newer", refreshed: "2026-12-01T02:00:00Z")
        try live.write(to: fixture.live)
        try saved.write(to: fixture.savedA)
        _ = try await fixture.store.syncActiveCredential()
        #expect(try Data(contentsOf: fixture.live) == saved)
        #expect(try Data(contentsOf: fixture.savedA) == saved)
    }

    @Test func differentPeopleInOneWorkspaceCannotOverwriteEachOthersProfile() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let original = try Data(contentsOf: fixture.savedA)
        let other = try TestAuthFixture.authJSON(accountID: "a", accessToken: "other-person", userID: "other-user")
        try other.write(to: fixture.live)
        let registry = try await fixture.store.syncActiveCredential()
        #expect(registry.accounts.count == 3)
        #expect(registry.activeAccountID != fixture.a.id)
        #expect(registry.accounts.first(where: { $0.id == registry.activeAccountID })?.userID == "other-user")
        #expect(try Data(contentsOf: fixture.savedA) == original)
    }

    @Test func externalLoginDuringPreparationIsPreserved() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let c = try fixture.credential("c", token: "new-c")
        let runtime = IntegrityRuntime(live: fixture.live, replacement: c, changeDuringPrepare: true)
        await #expect(throws: RuntimeSwitchError.credentialChanged) {
            try await SeamlessSwitchService(store: fixture.store, runtime: runtime).switchAccount(to: fixture.b.id)
        }
        #expect(try Data(contentsOf: fixture.live) == c)
        #expect(await runtime.calls == ["prepare", "release"])
    }

    @Test func externalLoginAfterSelectionIsNeverOverwrittenByRollback() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let c = try fixture.credential("c", token: "new-c")
        let runtime = IntegrityRuntime(live: fixture.live, replacement: c, changeDuringPrepare: false)
        await #expect(throws: RuntimeSwitchError.indeterminate) {
            try await SeamlessSwitchService(store: fixture.store, runtime: runtime).switchAccount(to: fixture.b.id)
        }
        #expect(try Data(contentsOf: fixture.live) == c)
        #expect(await runtime.calls == ["prepare", "select:b", "select:a"])
    }

    @Test func indeterminateSelectionCannotAttemptRollbackOrRelease() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let active = try Data(contentsOf: fixture.live)
        let runtime = IntegrityRuntime(live: fixture.live, replacement: nil, changeDuringPrepare: false,
                                       indeterminateSelect: true)
        await #expect(throws: RuntimeSwitchError.indeterminate) {
            try await SeamlessSwitchService(store: fixture.store, runtime: runtime).switchAccount(to: fixture.b.id)
        }
        #expect(await runtime.calls == ["prepare", "select:b"])
        #expect(try Data(contentsOf: fixture.live) == active)
        #expect(try await fixture.store.loadRegistry().activeAccountID == fixture.a.id)
    }

    @Test @MainActor func activeQuotaUsesTheCanonicalHomeAndInactiveQuotaUsesItsProfile() async throws {
        let fixture = try await IntegrityFixture()
        defer { fixture.clean() }
        let client = IntegrityClient()
        let controller = AccountController(store: fixture.store, codex: client,
            switchService: SeamlessSwitchService(store: fixture.store,
                runtime: IntegrityRuntime(live: fixture.live, replacement: nil, changeDuringPrepare: false)))
        await controller.start()
        controller.refreshWeeklyUsage()
        await controller.waitForWeeklyUsageRefresh()
        #expect(Set(await client.homes) == Set([fixture.active, await fixture.store.profileHome(id: fixture.b.id)]))
        #expect(controller.usageStates[fixture.a.id]?.displayedUsage?.remainingPercent == 80)
    }

    @Test func nativeAuthLocksProtectTheCompareAndSwap() async throws {
        #if os(macOS)
        for (sidecar, mode) in [("auth.lock", "flock"), ("auth.lock", "lockf"), ("auth.json.lock", "flock")] {
            let fixture = try await IntegrityFixture()
            defer { fixture.clean() }
            let original = try Data(contentsOf: fixture.live)
            let replacement = try fixture.credential("c", token: "external-c")
            let replacementFile = fixture.root.appending(path: "replacement.json")
            try replacement.write(to: replacementFile)
            let process = Process()
            let input = Pipe(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-c", """
                import fcntl, os, pathlib, sys
                with open(sys.argv[1], 'a+b') as lock:
                    getattr(fcntl, sys.argv[2])(lock, fcntl.LOCK_EX)
                    os.write(1, b'1')
                    sys.stdin.buffer.read(1)
                    pathlib.Path(sys.argv[3]).write_bytes(pathlib.Path(sys.argv[4]).read_bytes())
                """, fixture.active.appending(path: sidecar).path, mode, fixture.live.path, replacementFile.path]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            defer { if process.isRunning { process.terminate() } }
            #expect(output.fileHandleForReading.readData(ofLength: 1) == Data("1".utf8))
            let task = Task { try await fixture.store.activateTargetCredential(id: fixture.b.id, replacing: original) }
            try await Task.sleep(for: .milliseconds(50))
            #expect(try Data(contentsOf: fixture.live) == original)
            try input.fileHandleForWriting.write(contentsOf: Data("1".utf8))
            try input.fileHandleForWriting.close()
            await #expect(throws: RuntimeSwitchError.credentialChanged) { try await task.value }
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            #expect(try Data(contentsOf: fixture.live) == replacement)
        }
        #endif
    }
}

private struct IntegrityFixture {
    let root: URL
    let base: URL
    let active: URL
    let store: AccountStore
    let a: AccountProfile
    let b: AccountProfile
    var live: URL { active.appending(path: "auth.json") }
    var savedA: URL { base.appending(path: "accounts/\(a.id.uuidString)/auth.json") }

    init() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "credential-integrity-\(UUID())")
        base = root.appending(path: "store")
        active = root.appending(path: "active")
        store = AccountStore(baseURL: base, activeHomeURL: active)
        try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
        try TestAuthFixture.authJSON(accountID: "a", accessToken: "old-a", userID: "user-a")
            .write(to: active.appending(path: "auth.json"))
        a = try #require(try await store.syncActiveCredential().accounts.first)
        b = AccountProfile(id: UUID(), displayName: "b", email: nil, accountID: "b", createdAt: Date(), userID: "user-b")
        let home = try await store.createProfileDirectory(id: b.id)
        try TestAuthFixture.authJSON(accountID: "b", accessToken: "old-b", userID: "user-b")
            .write(to: home.appending(path: "auth.json"))
        try await store.addProfile(b)
    }

    func credential(_ id: String, token: String, refreshed: String? = nil) throws -> Data {
        try TestAuthFixture.authJSON(accountID: id, accessToken: token, userID: "user-\(id)", lastRefresh: refreshed)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}

private actor IntegrityRuntime: RuntimeAccountSwitching {
    let live: URL
    let replacement: Data?
    let changeDuringPrepare: Bool
    let indeterminateSelect: Bool
    var calls: [String] = []
    init(live: URL, replacement: Data?, changeDuringPrepare: Bool, indeterminateSelect: Bool = false) {
        self.live = live; self.replacement = replacement; self.changeDuringPrepare = changeDuringPrepare
        self.indeterminateSelect = indeterminateSelect
    }
    func prepare(profileHome: URL) throws {
        calls.append("prepare")
        if changeDuringPrepare, let replacement { try replacement.write(to: live) }
    }
    func select(profileHome: URL, expectedAccountID: String) throws {
        calls.append("select:\(expectedAccountID)")
        if indeterminateSelect { throw RuntimeSwitchError.indeterminate }
        if !changeDuringPrepare, expectedAccountID == "b", let replacement { try replacement.write(to: live) }
    }
    func release() { calls.append("release") }
}

private actor IntegrityClient: AccountClient {
    var homes: [URL] = []
    func readIdentity(profileHome: URL) async throws -> AccountIdentity {
        try #require(try CredentialIdentity.read(from: profileHome))
    }
    func readWeeklyUsage(profileHome: URL) async throws -> WeeklyUsage {
        homes.append(profileHome)
        return WeeklyUsage(remainingPercent: 80, resetsAt: Date().addingTimeInterval(3600))
    }
    func login(profileHome: URL) async throws -> AccountIdentity { throw CodexClientError.identityUnavailable }
    func consumeResetCredit(profileHome: URL, creditID: String, idempotencyKey: String) async throws -> ResetCreditOutcome { .noCredit }
}
