import Foundation
import Testing
@testable import SwitcherCore
@testable import CodexAccountSwitcher

@MainActor
struct DesktopSetupTests {
    private let profile = AccountProfile(id: UUID(), displayName: "Fixture", email: "fixture@example.test",
        accountID: "workspace-A", createdAt: Date())

    @Test func livePreflightUsesTheBoundedRunnerForRealCommands() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "desktop-preflight-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "native-codex")
        try Data("#!/bin/sh\nprintf 'codex-cli 0.174.0-alpha.17\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let installation = DesktopInstallation(application: root.appending(path: "Codex.app"), executable: executable)
        for _ in 0..<10 { try await LiveDesktopSetupSystem().preflight(installation) }
        try Data("#!/bin/sh\nexit 23\n".utf8).write(to: executable)
        await #expect(throws: DesktopSetupError.self) { try await LiveDesktopSetupSystem().preflight(installation) }
    }

    @Test func laterDoesNotQuitOrLaunchAndLeavesRestartRequired() async {
        let system = SetupSystemFixture()
        system.approvesRestart = false
        let setup = DesktopSetupCoordinator(system: system) { pid, _ in pid == 20 }
        await setup.connect(profile: profile)
        #expect(setup.state == .restartRequired)
        #expect(system.calls == ["discover", "preflight", "status", "approve"])
        #expect(system.pid == 10)
    }

    @Test func preflightFailureLeavesTheRunningDesktopUntouched() async {
        let system = SetupSystemFixture()
        system.preflightError = true
        let setup = DesktopSetupCoordinator(system: system) { _, _ in true }
        await setup.connect(profile: profile)
        #expect(setup.state == .failed("Fixture preflight failure"))
        #expect(system.calls == ["discover", "preflight"])
        #expect(system.pid == 10)
    }

    @Test func onlyTheVerifiedLaunchedProcessBecomesReady() async {
        let system = SetupSystemFixture()
        var checked: [Int32] = []
        let setup = DesktopSetupCoordinator(system: system) { pid, account in
            checked.append(pid)
            return pid == 20 && account.accountID == "workspace-A"
        }
        await setup.connect(profile: profile)
        #expect(setup.state == .ready)
        #expect(checked == [10, 20])
        #expect(system.calls == ["discover", "preflight", "status", "approve", "install", "quit", "launch"])
    }

    @Test func installedAndConnectedSetupDoesNotAskForAnotherRestart() async {
        let system = SetupSystemFixture()
        system.status = .installed
        let setup = DesktopSetupCoordinator(system: system) { _, _ in true }
        await setup.connect(profile: profile)
        #expect(setup.state == .ready)
        #expect(system.calls == ["discover", "preflight", "status"])
    }

    @Test(arguments: [DesktopIntegrationStatus.missing, .needsRepair])
    func healthyExistingBridgeSavesSetupWithoutRestarting(status: DesktopIntegrationStatus) async {
        let system = SetupSystemFixture()
        system.status = status
        var checked: [Int32] = []
        let setup = DesktopSetupCoordinator(system: system) { pid, _ in checked.append(pid); return true }
        await setup.connect(profile: profile)
        #expect(setup.state == .ready)
        #expect(checked == [10, 10])
        #expect(system.calls == ["discover", "preflight", "status", "install"])
    }

    @Test(arguments: [false, true])
    func changedProcessDuringInstallationRequiresRestartApproval(approvesRestart: Bool) async {
        let system = SetupSystemFixture()
        system.pidAfterInstall = 11
        system.approvesRestart = approvesRestart
        let setup = DesktopSetupCoordinator(system: system) { pid, _ in pid == 10 || pid == 20 }
        await setup.connect(profile: profile)
        #expect(setup.state == (approvesRestart ? .ready : .restartRequired))
        #expect(system.calls == ["discover", "preflight", "status", "install", "approve"]
            + (approvesRestart ? ["install", "quit", "launch"] : []))
        #expect(system.pid == (approvesRestart ? 20 : 11))
    }

    @Test func ordinaryReopenVerifiesNewProcessWithoutInstallingOrRestarting() async {
        let system = SetupSystemFixture()
        let setup = DesktopSetupCoordinator(system: system) { pid, _ in pid == system.pid }
        await setup.connect(profile: profile)
        system.pid = nil
        await setup.refresh(profile: profile)
        #expect(!setup.state.isReady)
        system.pid = 30
        system.calls = []
        await setup.refresh(profile: profile)
        #expect(setup.state == .ready)
        #expect(system.calls == ["status"])
    }

    @Test(arguments: [DesktopIntegrationStatus.missing, .needsRepair])
    func removedOrObsoleteSetupCannotRemainReady(status: DesktopIntegrationStatus) async {
        let system = SetupSystemFixture()
        var checks = 0
        let setup = DesktopSetupCoordinator(system: system) { _, _ in checks += 1; return true }
        await setup.connect(profile: profile)
        system.status = status
        await setup.refresh(profile: profile)
        #expect(!setup.state.isReady)
        #expect(checks == 2)
    }

    @Test func failedInstallationLeavesRunningDesktopUntouched() async {
        let system = SetupSystemFixture()
        system.installError = true
        let setup = DesktopSetupCoordinator(system: system) { _, _ in true }
        await setup.connect(profile: profile)
        #expect(setup.state == .failed("Fixture installation failure"))
        #expect(system.calls == ["discover", "preflight", "status", "install"])
        #expect(system.pid == 10)
    }

    @Test func removalWorksEvenWhenTheApplicationCanNoLongerBeDiscovered() async {
        let system = SetupSystemFixture()
        system.discoveryError = true
        system.status = .installed
        let setup = DesktopSetupCoordinator(system: system) { _, _ in true }
        await setup.openNormally()
        #expect(system.status == .missing)
        #expect(system.calls == ["discover", "remove"])
        #expect(!setup.state.isReady)
    }

    @Test func failedRemovalDoesNotQuitOrLaunchCodex() async {
        let system = SetupSystemFixture()
        system.removeError = true
        let setup = DesktopSetupCoordinator(system: system) { _, _ in true }
        await setup.openNormally()
        #expect(system.calls == ["discover", "approve-recovery", "remove"])
        #expect(system.pid == 10)
    }

    @Test func appLaunchWithoutReadinessTimesOutAndCanRecoverNormally() async {
        let system = SetupSystemFixture()
        let setup = DesktopSetupCoordinator(system: system, timeout: .milliseconds(1)) { _, _ in false }
        await setup.connect(profile: profile)
        #expect(!setup.state.isReady)
        guard case .failed = setup.state else { Issue.record("Expected connection timeout"); return }
        await setup.openNormally()
        #expect(setup.state == .restartRequired)
        #expect(system.calls.suffix(4) == ["approve-recovery", "remove", "quit", "launch"])
    }

    @Test func readinessErrorsNeverLeaveReadyAndClosedDesktopPausesConnection() async {
        let system = SetupSystemFixture()
        var ready = true
        let setup = DesktopSetupCoordinator(system: system) { _, _ in ready }
        await setup.connect(profile: profile)
        #expect(setup.state.isReady)
        ready = false
        await setup.refresh(profile: profile)
        #expect(setup.state == .restartRequired)
        ready = true
        await setup.refresh(profile: profile)
        #expect(setup.state.isReady)
        system.pid = nil
        await setup.refresh(profile: profile)
        #expect(setup.state == .waitingForCodex)
    }

    @Test func failedGracefulQuitDoesNotLaunchAnotherDesktop() async {
        let system = SetupSystemFixture()
        system.quitError = true
        let setup = DesktopSetupCoordinator(system: system) { pid, _ in pid == 20 }
        await setup.connect(profile: profile)
        #expect(!setup.state.isReady)
        #expect(!system.calls.contains("launch"))
        #expect(system.pid == 10)
    }

    @Test func registrationIsRequiredBeforeAnyDesktopChanges() async {
        let system = SetupSystemFixture()
        let setup = DesktopSetupCoordinator(system: system) { _, _ in true }
        await setup.connect(profile: nil)
        #expect(system.calls.isEmpty)
        #expect(!setup.state.isReady)
    }

    @Test func readinessRequiresTheDesktopProcessHomeAndPersonIdentity() throws {
        let account = AccountProfile(id: UUID(), displayName: "Fixture", email: "fixture@example.test",
            accountID: "workspace-A", createdAt: Date(), userID: "user-A")
        let home = URL(fileURLWithPath: "/tmp/switcher-readiness-home")
        var row: [String: Any] = ["protocolVersion": 2, "runtimeID": "runtime-1", "nativePID": 123,
            "parentPID": 19, "ancestorPIDs": [19, 20], "runtimeVersion": "0.174.0-alpha.17",
            "providerPreserving": true, "initialized": true, "canSwitch": true,
            "identityKnown": true, "accountID": "workspace-A", "userID": "user-A", "activeHome": home.path]
        func matches(_ rows: [[String: Any]]) throws -> Bool {
            let bytes = try JSONSerialization.data(withJSONObject: rows)
            return DesktopRuntimeReadiness.matches(try JSONDecoder().decode(JSONValue.self, from: bytes),
                desktopPID: 20, profile: account, activeHome: home)
        }
        #expect(try matches([row]))
        for (field, value) in [("protocolVersion", 1), ("providerPreserving", false), ("identityKnown", false),
            ("userID", "different-person"), ("accountID", "workspace-B"), ("activeHome", "/different/home"),
            ("initialized", false), ("canSwitch", false), ("runtimeVersion", "unknown")] as [(String, Any)] {
            var invalid = row
            invalid[field] = value
            #expect(try !matches([invalid]))
        }
        row["ancestorPIDs"] = [19, 99]
        #expect(try !matches([row]))
        #expect(try !matches([]))
    }

    @Test func readinessWaitsThroughTransientHelperStartupFailure() async {
        let system = SetupSystemFixture()
        var attempts = 0
        let setup = DesktopSetupCoordinator(system: system) { _, _ in
            attempts += 1
            if attempts == 1 { throw DesktopSetupError.message("Socket not ready") }
            return true
        }
        await setup.connect(profile: profile)
        #expect(setup.state.isReady)
        #expect(attempts == 2)
    }

    @Test func olderReadinessCannotOverrideAConnectingSetup() async {
        let system = SetupSystemFixture()
        system.status = .installed
        var checks: [CheckedContinuation<Bool, Never>] = []
        let setup = DesktopSetupCoordinator(system: system) { _, _ in
            await withCheckedContinuation { checks.append($0) }
        }
        let refresh = Task { await setup.refresh(profile: profile) }
        while checks.isEmpty { await Task.yield() }
        let connect = Task { await setup.connect(profile: profile) }
        while checks.count < 2 { await Task.yield() }
        checks[0].resume(returning: true)
        await refresh.value
        #expect(setup.state == .connecting)
        checks[1].resume(returning: true)
        await connect.value
        #expect(setup.state == .ready)
    }

    @Test func exitedProcessCannotBecomeReady() async {
        let system = SetupSystemFixture()
        let setup = DesktopSetupCoordinator(system: system) { _, _ in
            system.pid = nil
            return true
        }
        await setup.connect(profile: profile)
        #expect(!setup.state.isReady)
    }

    @Test func readinessAcceptsTheRuntimeGeneratedContractFixture() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "scripts/fixtures/bridge-v2-status.json")
        let row = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: fixture))
        let account = AccountProfile(id: UUID(), displayName: "Fixture", email: nil,
            accountID: "workspace-A", createdAt: Date(), userID: "user-A")
        #expect(DesktopRuntimeReadiness.matches(.array([row]), desktopPID: 20, profile: account,
            activeHome: URL(fileURLWithPath: "/private/tmp/switcher-readiness-home")))
    }

    @Test(arguments: [false, true])
    func olderHealthCheckCannotRestoreInvalidatedAccountConfirmation(reconnect: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "setup-health-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data(#"{"tokens":{"account_id":"workspace-A"}}"#.utf8).write(to: home.appending(path: "auth.json"))
        let store = AccountStore(baseURL: root.appending(path: "store"), activeHomeURL: home)
        try await store.seedActiveProfile(profile)
        var check: CheckedContinuation<Bool, Never>?
        var suspend = false
        let setup = DesktopSetupCoordinator(system: SetupSystemFixture()) { _, _ in
            if suspend { return await withCheckedContinuation { check = $0 } }
            return true
        }
        await setup.connect(profile: profile)
        let model = AppModel(store: store, codex: SetupClientFixture(), switchService: SetupSwitchFixture(), desktopSetup: setup)
        await model.start()
        #expect(model.activeAccountID == profile.id)
        model.setRuntimeIdentityConfirmed(true)
        suspend = true
        let refresh = Task {
            if reconnect { await model.connectCodex() }
            else { await model.refreshConnection() }
        }
        while check == nil { await Task.yield() }
        model.setRuntimeIdentityConfirmed(true)
        model.setRuntimeIdentityConfirmed(false)
        check?.resume(returning: true)
        await refresh.value
        #expect(!model.runtimeIdentityConfirmed)
    }

    @Test func discoveryAcceptsRenamedApplicationsAndSkipsWrongOrIncompleteBundles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "setup-discovery-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        func application(_ name: String, identifier: String, hasEngine: Bool) throws -> URL {
            let app = root.appending(path: name)
            let contents = app.appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = try PropertyListSerialization.data(fromPropertyList:
                ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL"], format: .xml, options: 0)
            try info.write(to: contents.appending(path: "Info.plist"))
            if hasEngine {
                let executable = contents.appending(path: "Resources/codex")
                try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("fixture".utf8).write(to: executable)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            }
            return app
        }
        let wrong = try application("Codex.app", identifier: "test.wrong", hasEngine: true)
        let incomplete = try application("Incomplete.app", identifier: DesktopInstallation.bundleID, hasEngine: false)
        let renamed = try application("My Codex.app", identifier: DesktopInstallation.bundleID, hasEngine: true)
        #expect(try DesktopInstallation.find(in: [wrong, incomplete, renamed]).application == renamed.resolvingSymlinksInPath())
        #expect(throws: (any Error).self) { try DesktopInstallation.find(in: [wrong, incomplete]) }
    }
}

private struct SetupClientFixture: AccountClient {
    func readIdentity(profileHome: URL) async throws -> AccountIdentity { throw CancellationError() }
    func readWeeklyUsage(profileHome: URL) async throws -> WeeklyUsage { throw CancellationError() }
    func login(profileHome: URL) async throws -> AccountIdentity { throw CancellationError() }
    func consumeResetCredit(profileHome: URL, creditID: String, idempotencyKey: String) async throws -> ResetCreditOutcome {
        throw CancellationError()
    }
}

private struct SetupSwitchFixture: SwitchServicing {
    func switchAccount(to targetID: UUID) async throws { throw CancellationError() }
}

@MainActor
private final class SetupSystemFixture: DesktopSetupSystem {
    var calls: [String] = []
    var pid: Int32? = 10
    var approvesRestart = true
    var preflightError = false
    var quitError = false
    var status: DesktopIntegrationStatus = .missing
    var installError = false
    var pidAfterInstall: Int32?
    var removeError = false
    var discoveryError = false
    let installation = DesktopInstallation(application: URL(fileURLWithPath: "/fixture/Codex.app"),
        executable: URL(fileURLWithPath: "/fixture/Codex.app/codex"))

    func discover(selectedApplication: URL?) throws -> DesktopInstallation {
        calls.append("discover")
        if discoveryError { throw DesktopSetupError.message("Fixture application missing") }
        return installation
    }
    func preflight(_ installation: DesktopInstallation) async throws {
        calls.append("preflight")
        if preflightError { throw DesktopSetupError.message("Fixture preflight failure") }
    }
    func runningPID(_ installation: DesktopInstallation) -> Int32? { pid }
    func integrationStatus(_ installation: DesktopInstallation) async throws -> DesktopIntegrationStatus {
        calls.append("status")
        return status
    }
    func installIntegration(_ installation: DesktopInstallation) async throws {
        calls.append("install")
        if installError { throw DesktopSetupError.message("Fixture installation failure") }
        status = .installed
        if let pidAfterInstall { pid = pidAfterInstall }
    }
    func removeIntegration() async throws {
        calls.append("remove")
        if removeError { throw DesktopSetupError.message("Fixture removal failure") }
        status = .missing
    }
    func approveRestart(recovery: Bool) -> Bool {
        calls.append(recovery ? "approve-recovery" : "approve")
        return approvesRestart
    }
    func quit(_ installation: DesktopInstallation) async throws {
        calls.append("quit")
        if quitError { throw DesktopSetupError.message("Fixture refused to quit") }
        pid = nil
    }
    func launch(_ installation: DesktopInstallation) async throws -> Int32 {
        calls.append("launch")
        pid = 20
        return 20
    }
}
