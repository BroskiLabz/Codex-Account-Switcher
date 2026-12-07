import Foundation
import Testing
@testable import SwitcherCore
@testable import SwitcherHost

@MainActor
struct BackgroundPollingAndSettingsTests {
    @Test func slowUsageReadAcrossPollTicksContinuesPollingWithoutOverlap() async throws {
        let fixture = try PollingFixture()
        try await fixture.withCleanup {
            try fixture.writeActiveCredential()

            await fixture.client.blockNextRead()
            await fixture.model.start()
            #expect(!fixture.model.settings.autoResetEnabled)

            await fixture.model.startBackgroundUsageRefresh(every: .milliseconds(70))
            try await fixture.waitFor("read #1 to start") { await fixture.client.readCount >= 1 }

            // Multiple poll ticks elapse while read #1 is still running; max concurrent reads stays 1.
            try await Task.sleep(for: .milliseconds(250))
            #expect(await fixture.client.readCount == 1)
            #expect(await fixture.client.maxConcurrentReads == 1)

            // Calling startBackgroundUsageRefresh again retains a single polling loop.
            await fixture.model.startBackgroundUsageRefresh(every: .milliseconds(70))
            await fixture.client.releaseBlockedReads()

            try await fixture.waitFor("read #2 to start") { await fixture.client.readCount >= 2 }
            #expect(await fixture.client.maxConcurrentReads == 1)

            fixture.model.stopBackgroundUsageRefresh()
            try await fixture.waitForWeeklyUsageRefresh("background polling stop")
            let countAfterStop = await fixture.client.readCount
            try await Task.sleep(for: .milliseconds(220))
            #expect(await fixture.client.readCount == countAfterStop)
        }
    }

    @Test func stoppingBackgroundRefreshDuringStartPreventsZombiePolling() async throws {
        let fixture = try PollingFixture()
        try await fixture.withCleanup {
            let oldProfile = AccountProfile(
                id: UUID(),
                displayName: "Old",
                email: "old@example.test",
                accountID: "old-account",
                createdAt: Date()
            )
            let oldHome = try await fixture.store.createProfileDirectory(id: oldProfile.id)
            try TestAuthFixture.authJSON(accountID: "old-account", email: "old@example.test", accessToken: "v1")
                .write(to: oldHome.appendingPathComponent("auth.json"))
            try await fixture.store.addProfile(oldProfile)
            try await fixture.store.commitActiveAccountID(oldProfile.id)

            // Updated active credential bytes trigger `syncActiveIdentity` -> `stopUsageSession`, letting us pause inside `start()`.
            try TestAuthFixture.authJSON(accountID: "old-account", email: "old@example.test", accessToken: "v2")
                .write(to: fixture.active.appendingPathComponent("auth.json"))
            await fixture.client.blockNextStopSession()

            var startCompleted = false
            let startTask = Task {
                await fixture.model.startBackgroundUsageRefresh(every: .milliseconds(50))
                startCompleted = true
            }
            defer { startTask.cancel() }
            try await fixture.waitFor("stopUsageSession to start") { await fixture.client.stopStarted }
            fixture.model.stopBackgroundUsageRefresh()
            await fixture.client.releaseBlockedStopSession()
            try await fixture.waitFor("background polling start to finish") { startCompleted }

            try await Task.sleep(for: .milliseconds(180))
            #expect(await fixture.client.readCount == 0)
        }
    }

    @Test func autoResetCheckpointCollidingWithBusyRefreshCatchesUpAndConsumesOnce() async throws {
        let fixture = try PollingFixture()
        try await fixture.withCleanup {
            try fixture.writeActiveCredential()

            // Enable auto-reset first, then put the 10-minute checkpoint ~2s ahead so setup finishes before the deadline.
            await fixture.model.start()
            await fixture.model.setAutoResetEnabled(true)
            try await fixture.waitForWeeklyUsageRefresh("initial auto-reset refresh")
            let checkpointAt = Date().addingTimeInterval(2.0)
            await fixture.client.setResetExpiry(checkpointAt.addingTimeInterval(600))
            await fixture.model.startBackgroundUsageRefresh(every: .seconds(60))
            try await fixture.waitForWeeklyUsageRefresh("checkpoint setup refresh")
            let readsBeforeBusyWindow = await fixture.client.readCount
            #expect(await fixture.client.consumeCalls == 0)

            // Start a gated manual refresh before the checkpoint arrives so the checkpoint hits an in-flight read.
            await fixture.client.blockNextRead()
            fixture.model.refreshWeeklyUsage()
            try await fixture.waitFor("manual refresh to block") {
                let reads = await fixture.client.readCount
                let blocked = await fixture.client.blockedReadCount
                return reads >= readsBeforeBusyWindow + 1 && blocked == 1
            }
            try #require(checkpointAt > Date(), "Checkpoint elapsed before the manual refresh was blocked.")

            // Wait past the checkpoint deadline while the refresh is still blocked.
            let waitSeconds = max(0.25, checkpointAt.timeIntervalSinceNow + 0.25)
            try await Task.sleep(for: .seconds(waitSeconds))
            #expect(await fixture.client.consumeCalls == 0)

            await fixture.client.releaseBlockedReads()
            try await fixture.waitFor("reset credit consumption") { await fixture.client.consumeCalls >= 1 }
            try await fixture.waitForWeeklyUsageRefresh("post-checkpoint refresh")

            #expect(await fixture.client.consumeCalls == 1)
            #expect(fixture.model.visibleError == nil)
        }
    }

    @Test func pollingWaitsTimeOutWithDiagnosticsAndRespectCancellation() async throws {
        let fixture = try PollingFixture()
        try await fixture.withCleanup {
            do {
                try await fixture.waitFor("missing read", timeout: .milliseconds(20)) { false }
                Issue.record("A missing event must time out.")
            } catch let error as PollingWaitError {
                #expect(error.description.contains("missing read"))
                #expect(error.description.contains("reads=0, activeReads=0, blockedReads=0, consumes=0"))
                #expect(error.description.contains("isMutating=false"))
            }
            var waiting = false
            let waiter = Task { try await fixture.waitFor("cancelled wait") { waiting = true; return false } }
            try await fixture.waitFor("cancellation probe to start") { waiting }
            waiter.cancel()
            do {
                try await waiter.value
                Issue.record("A cancelled wait must throw.")
            } catch is CancellationError {}
        }
    }

    @Test func concurrentSettingsUpdatesSerializeAndSurfaceWriteFailures() async throws {
        let fixture = try PollingFixture()
        try await fixture.withCleanup {
            await fixture.model.start()

            await withTaskGroup(of: Void.self) { group in
                group.addTask { await fixture.model.setLanguage(.italian) }
                group.addTask { await fixture.model.setShowsMenuBarPercentage(false) }
                group.addTask { await fixture.model.setShowsFiveHourUsage(true) }
                group.addTask { await fixture.model.setStatusBarUsageWindow(.weekly) }
                group.addTask { await fixture.model.setAutoResetEnabled(true) }
                group.addTask { await fixture.model.setPopoverAccountRows(.eight) }
                group.addTask { try? await fixture.model.setLowUsageThreshold(25) }
            }

            let reloaded = AccountStore(baseURL: fixture.storeURL, activeHomeURL: fixture.active)
            let persisted = try await reloaded.loadSettings()
            #expect(persisted.language == .italian)
            #expect(persisted.showsMenuBarPercentage == false)
            #expect(persisted.showsFiveHourUsage == true)
            #expect(persisted.statusBarUsageWindow == .weekly)
            #expect(persisted.autoResetEnabled == true)
            #expect(persisted.popoverAccountRows == .eight)
            #expect(persisted.lowUsageThreshold == 25)
            #expect(fixture.model.visibleError == nil)

            // Replace `settings.json` with a directory so writing fails and surfaces an error.
            let settingsURL = fixture.storeURL.appendingPathComponent("settings.json")
            try FileManager.default.removeItem(at: settingsURL)
            try FileManager.default.createDirectory(at: settingsURL, withIntermediateDirectories: false)
            await fixture.model.setLanguage(.english)
            #expect(fixture.model.visibleError != nil)
            #expect(fixture.model.snapshot(includeStrings: false).error != nil)
        }
    }

    @Test func pollingFixtureDrainsBlockedReadAfterTimeout() async throws {
        let fixture = try PollingFixture()
        do {
            try await fixture.withCleanup {
                try fixture.writeActiveCredential()
                await fixture.client.blockNextRead()
                await fixture.model.startBackgroundUsageRefresh(every: .seconds(60))
                try await fixture.waitFor("gated cleanup probe") { await fixture.client.blockedReadCount == 1 }
                try await fixture.waitFor("deliberate missing event", timeout: .milliseconds(20)) { false }
            }
            Issue.record("The missing event must fail before cleanup.")
        } catch let error as PollingWaitError {
            #expect(error.description.contains("deliberate missing event"))
            #expect(error.description.contains("blockedReads=1"))
        }
        #expect(await fixture.client.activeReads == 0)
        #expect(await fixture.client.blockedReadCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
    }

    @Test func pollingFixtureDrainsBlockedReadAfterCancellation() async throws {
        let fixture = try PollingFixture()
        let running = Task {
            try await fixture.withCleanup {
                try fixture.writeActiveCredential()
                await fixture.client.blockNextRead()
                await fixture.model.startBackgroundUsageRefresh(every: .seconds(60))
                try await fixture.waitFor("cancelled fixture body") { false }
            }
        }
        try await fixture.waitFor("cancelled fixture read to block") { await fixture.client.blockedReadCount == 1 }
        running.cancel()
        do {
            try await running.value
            Issue.record("The cancelled fixture body must throw.")
        } catch is CancellationError {}
        #expect(await fixture.client.activeReads == 0)
        #expect(await fixture.client.blockedReadCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
    }

    @Test func hostInitializeSendsSingleSnapshotInSavedLanguageAndDeduplicatesStrings() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("switcher-host-test-\(UUID())")
        let dataURL = root.appendingPathComponent("data")
        let activeURL = root.appendingPathComponent("active")
        try FileManager.default.createDirectory(at: activeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try await AccountStore(baseURL: dataURL, activeHomeURL: activeURL)
            .updateSettings { $0.language = .simplifiedChinese }

        let collector = HostLineCollector()
        let host = Host(
            environment: [
                "CODEX_SWITCHER_DATA_HOME": dataURL.path,
                "CODEX_HOME": activeURL.path,
            ],
            writeOutput: { collector.append($0) }
        )
        defer { host.shutdown() }

        host.accept(#"{"id":1,"command":"initialize"}"#)
        await host.waitForIdle()
        let initEnvelopes = try collector.drain()
        let initSnapshots = initEnvelopes.filter { $0.kind == "snapshot" }
        #expect(initSnapshots.count == 1)
        #expect(initSnapshots[0].state?.settings.language == "simplifiedChinese")
        #expect(initSnapshots[0].state?.strings?["manage"] == "管理账号")
        #expect(initEnvelopes.contains { $0.kind == "completed" && $0.id == 1 && $0.error == nil })

        host.accept(#"{"id":2,"command":"percentage","value":false}"#)
        await host.waitForIdle()
        let percentageEnvelopes = try collector.drain()
        let percentageSnapshots = percentageEnvelopes.filter { $0.kind == "snapshot" }
        #expect(percentageSnapshots.count == 1)
        #expect(percentageSnapshots[0].state?.settings.showsMenuBarPercentage == false)
        #expect(percentageSnapshots[0].state?.strings == nil)

        host.accept(#"{"id":3,"command":"language","language":"italian"}"#)
        await host.waitForIdle()
        let languageEnvelopes = try collector.drain()
        let languageSnapshots = languageEnvelopes.filter { $0.kind == "snapshot" }
        #expect(languageSnapshots.count == 1)
        #expect(languageSnapshots[0].state?.settings.language == "italian")
        #expect(languageSnapshots[0].state?.strings?["manage"] == "Gestisci account")
        let snapshotIndex = try #require(languageEnvelopes.firstIndex { $0.kind == "snapshot" })
        let completedIndex = try #require(languageEnvelopes.firstIndex { $0.kind == "completed" && $0.id == 3 })
        #expect(snapshotIndex < completedIndex)
    }

    @Test func hostCoalescesBurstStateChangesIntoSingleSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("switcher-host-coalesce-\(UUID())")
        let dataURL = root.appendingPathComponent("data")
        let activeURL = root.appendingPathComponent("active")
        try FileManager.default.createDirectory(at: activeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let collector = HostLineCollector()
        let host = Host(
            environment: [
                "CODEX_SWITCHER_DATA_HOME": dataURL.path,
                "CODEX_HOME": activeURL.path,
            ],
            writeOutput: { collector.append($0) }
        )
        defer { host.shutdown() }

        host.accept(#"{"id":1,"command":"initialize"}"#)
        await host.waitForIdle()
        _ = try collector.drain()

        let controller = try #require(host.controller)
        for _ in 0..<5 {
            controller.onChange?()
        }
        await host.waitForIdle()

        let burstSnapshots = try collector.drain().filter { $0.kind == "snapshot" }
        #expect(burstSnapshots.count == 1)
    }

    @Test func hostHandlesAccountNotesLowUsageThresholdAndLowUsageEnvelope() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("switcher-host-pr51-\(UUID())")
        let dataURL = root.appendingPathComponent("data")
        let activeURL = root.appendingPathComponent("active")
        try FileManager.default.createDirectory(at: activeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try TestAuthFixture.authJSON(
            accountID: "host-account",
            email: "host@example.test",
            accessToken: "host-token"
        ).write(to: activeURL.appendingPathComponent("auth.json"))

        let collector = HostLineCollector()
        let host = Host(
            environment: [
                "CODEX_SWITCHER_DATA_HOME": dataURL.path,
                "CODEX_HOME": activeURL.path,
            ],
            writeOutput: { collector.append($0) }
        )
        defer { host.shutdown() }

        host.accept(#"{"id":1,"command":"initialize"}"#)
        await host.waitForIdle()
        _ = try collector.drain()

        let controller = try #require(host.controller)
        let accountID = try #require(controller.accounts.first?.id)

        host.accept(#"{"id":2,"command":"setAccountNote","accountID":"\#(accountID.uuidString)","note":"  Team Lead  "}"#)
        await host.waitForIdle()
        let noteEnvelopes = try collector.drain()
        let noteSnapshotIndex = try #require(noteEnvelopes.lastIndex { $0.kind == "snapshot" })
        let noteCompletedIndex = try #require(noteEnvelopes.firstIndex { $0.kind == "completed" && $0.id == 2 && $0.error == nil })
        #expect(noteSnapshotIndex < noteCompletedIndex)
        #expect(noteEnvelopes[noteSnapshotIndex].state?.accounts.first?.title == "Team Lead")
        #expect(noteEnvelopes[noteSnapshotIndex].state?.accounts.first?.profile.note == "Team Lead")

        host.accept(#"{"id":3,"command":"lowUsageThreshold","lowUsageThreshold":100}"#)
        await host.waitForIdle()
        let invalidEnvelopes = try collector.drain()
        let invalidCompleted = try #require(invalidEnvelopes.first { $0.kind == "completed" && $0.id == 3 })
        #expect(invalidCompleted.error != nil)

        host.accept(#"{"id":4,"command":"lowUsageThreshold","lowUsageThreshold":15}"#)
        await host.waitForIdle()
        let validEnvelopes = try collector.drain()
        let validSnapshot = try #require(validEnvelopes.last { $0.kind == "snapshot" })
        #expect(validSnapshot.state?.settings.lowUsageThreshold == 15)
        #expect(validEnvelopes.contains { $0.kind == "completed" && $0.id == 4 && $0.error == nil })

        controller.onLowUsage?("Low Codex Usage", "Team Lead has 12% left in the 5h window.")
        let lowUsageEnvelopes = try collector.drain()
        let alert = try #require(lowUsageEnvelopes.first { $0.kind == "lowUsage" })
        #expect(alert.title == "Low Codex Usage")
        #expect(alert.message == "Team Lead has 12% left in the 5h window.")
    }
}

@MainActor
private struct PollingFixture {
    let root: URL
    let storeURL: URL
    let active: URL
    let store: AccountStore
    let client: GatedPollingClient
    let model: AccountController

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("switcher-poll-test-\(UUID())")
        storeURL = root.appendingPathComponent("store")
        active = root.appendingPathComponent("active")
        try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
        store = AccountStore(baseURL: storeURL, activeHomeURL: active)
        client = GatedPollingClient()
        model = AccountController(
            store: store,
            codex: client,
            switchService: SwitchService(desktop: PollingDesktop(), store: store, codex: client)
        )
    }

    func writeActiveCredential() throws {
        try TestAuthFixture.authJSON(
            accountID: "poll-account",
            email: "poll@example.test",
            accessToken: "poll-token"
        ).write(to: active.appendingPathComponent("auth.json"))
    }

    func waitFor(_ phase: String, timeout: Duration = .seconds(10), until ready: () async -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !(await ready()) {
            try Task.checkCancellation()
            guard clock.now < deadline else {
                let state = await client.diagnostics
                let log = (try? String(contentsOf: model.resetExpiryLogURL, encoding: .utf8)) ?? "<unavailable>"
                throw PollingWaitError(description: "Timed out waiting for \(phase): \(state), accounts=\(model.accounts.count), isMutating=\(model.isMutating), error=\(String(describing: model.visibleError)), resetLog=\(log)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        try Task.checkCancellation()
    }

    func waitForWeeklyUsageRefresh(_ phase: String) async throws {
        var completed = false
        // An unstructured observer lets a timeout return even if the controller task is stuck.
        let observer = Task { await model.waitForWeeklyUsageRefresh(); completed = true }
        defer { observer.cancel() }
        try await waitFor(phase) { completed }
    }

    func withCleanup(_ body: () async throws -> Void) async throws {
        do { try await body() }
        catch { await clean(); throw error }
        await clean()
    }

    func clean() async {
        // Cleanup must drain the gates even when the test body was cancelled.
        await Task {
            model.stopBackgroundUsageRefresh()
            await client.releaseBlockedReads()
            await client.releaseBlockedStopSession()
            do { try await waitForWeeklyUsageRefresh("fixture teardown") }
            catch { Issue.record(error) }
            try? FileManager.default.removeItem(at: root)
        }.value
    }
}

private struct PollingWaitError: Error, CustomStringConvertible {
    let description: String
}

private actor GatedPollingClient: AccountClient {
    private(set) var readCount = 0
    private(set) var consumeCalls = 0
    private(set) var activeReads = 0
    private(set) var blockedReadCount = 0
    private(set) var maxConcurrentReads = 0
    private var shouldBlockRead = false
    private var shouldBlockStop = false
    private(set) var stopStarted = false
    private var resetExpiry: Date?
    private var consumed = false

    func blockNextRead() { shouldBlockRead = true }
    func blockNextStopSession() { shouldBlockStop = true }
    func setResetExpiry(_ date: Date) { resetExpiry = date }

    var diagnostics: String {
        "reads=\(readCount), activeReads=\(activeReads), blockedReads=\(blockedReadCount), consumes=\(consumeCalls), stopStarted=\(stopStarted)"
    }

    func releaseBlockedReads() { shouldBlockRead = false }
    func releaseBlockedStopSession() { shouldBlockStop = false }

    func stopUsageSession(profileHome: URL) async throws {
        stopStarted = true
        while shouldBlockStop {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func readIdentity(profileHome: URL) async throws -> AccountIdentity {
        AccountIdentity(accountID: "poll-account", email: "poll@example.test")
    }

    func readWeeklyUsage(profileHome: URL) async throws -> WeeklyUsage {
        readCount += 1
        activeReads += 1
        maxConcurrentReads = max(maxConcurrentReads, activeReads)
        defer { activeReads -= 1 }

        if shouldBlockRead {
            blockedReadCount += 1
            defer { blockedReadCount -= 1 }
            while shouldBlockRead {
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        return WeeklyUsage(
            remainingPercent: consumed ? 100 : 64,
            resetsAt: Date(timeIntervalSince1970: 2_000_000_000),
            fiveHourRemainingPercent: 40,
            resetCreditsRemaining: resetExpiry == nil ? nil : (consumed ? 0 : 1),
            resetCredits: consumed ? [] : resetExpiry.map {
                [BankedResetCredit(id: "fixture-credit", status: "available", resetType: "codexRateLimits", expiresAt: $0)]
            }
        )
    }

    func consumeResetCredit(profileHome: URL, creditID: String, idempotencyKey: String) async throws -> ResetCreditOutcome {
        consumeCalls += 1
        consumed = true
        return .reset
    }

    func login(profileHome: URL) async throws -> AccountIdentity {
        throw CodexClientError.loginFailed("Fixture login is disabled.")
    }
}

private struct PollingDesktop: DesktopControlling {
    func closeDesktop() async throws {}
    func reopenDesktop() async throws {}
}

private final class HostLineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) {
        lock.lock()
        buffer.append(data)
        lock.unlock()
    }

    func drain() throws -> [DecodedHostEnvelope] {
        lock.lock()
        let captured = buffer
        buffer.removeAll()
        lock.unlock()
        let lines = String(decoding: captured, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
        return try lines.map { try JSONDecoder().decode(DecodedHostEnvelope.self, from: Data($0.utf8)) }
    }
}

private struct DecodedHostEnvelope: Decodable {
    let kind: String
    let id: Int?
    let error: String?
    let title: String?
    let message: String?
    let state: DecodedHostSnapshot?
}

private struct DecodedHostSnapshot: Decodable {
    let accounts: [DecodedHostAccountRow]
    let settings: DecodedHostSettings
    let strings: [String: String]?
}

private struct DecodedHostAccountRow: Decodable {
    let profile: DecodedHostProfile
    let title: String
}

private struct DecodedHostProfile: Decodable {
    let note: String?
}

private struct DecodedHostSettings: Decodable {
    let language: String
    let showsMenuBarPercentage: Bool
    let lowUsageThreshold: Int?
}
