import Foundation
import Testing
@testable import CodexAccountSwitcher

@MainActor
struct DesktopIntegrationTests {
    @Test func defaultRunnerRepeatedlyReadsAnAbsentEnvironmentWithoutHanging() async throws {
        let key = "CODEX_SWITCHER_TEST_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let start = ContinuousClock.now
        for _ in 0..<30 {
            let result = try await DesktopIntegration.runLaunchctl(["getenv", key])
            #expect(result.status == 0)
            #expect(result.output.isEmpty)
            await Task.yield()
        }
        #expect(start.duration(to: .now) < .seconds(5))
    }

    @Test func runnerPreservesOutputStatusAndDiscardsStandardError() async throws {
        let result = try await DesktopSetupCommand.run(URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'fixture output\\n'; printf 'private stderr' >&2; exit 23"])
        #expect(result.status == 23)
        #expect(result.output == "fixture output\n")
        let empty = try await DesktopSetupCommand.run(URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
        #expect(empty.status == 0)
        #expect(empty.output.isEmpty)
    }

    @Test func runnerDrainsOutputLargerThanThePipeBuffer() async throws {
        let result = try await DesktopSetupCommand.run(URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", "import sys; sys.stdout.write('x' * 1048576)"])
        #expect(result.status == 0)
        #expect(result.output == String(repeating: "x", count: 1_048_576))
    }

    @Test func runnerDoesNotWaitForInheritedOutputAfterTheOwnedChildExits() async throws {
        let start = ContinuousClock.now
        let result = try await DesktopSetupCommand.run(URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "sleep 0.5 & printf done"])
        #expect(result.status == 0)
        #expect(result.output == "done")
        #expect(start.duration(to: .now) < .milliseconds(400))
    }

    @Test func runnerLaunchFailureReturnsWithoutWaiting() async {
        await #expect(throws: (any Error).self) {
            try await DesktopSetupCommand.run(URL(fileURLWithPath: "/nonexistent/codex-switcher-test"), arguments: [])
        }
    }

    @Test(arguments: [false, true])
    func runnerTimesOutAndReapsATermResistantChild(continuousOutput: Bool) async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let pidFile = fixture.root.appending(path: "child.pid")
        let loop = continuousOutput ? "while True: os.write(1, b'x' * 65536)" : "time.sleep(30)"
        let script = "import os, pathlib, signal, sys, time\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\npathlib.Path(sys.argv[1]).write_text(str(os.getpid()))\n\(loop)"
        let start = ContinuousClock.now
        await #expect(throws: DesktopSetupCommand.Failure.self) {
            try await DesktopSetupCommand.run(URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", script, pidFile.path], timeout: .milliseconds(300))
        }
        #expect(start.duration(to: .now) < .seconds(2))
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func runnerCancellationStopsItsOwnedChildBeforeReturning() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let pidFile = fixture.root.appending(path: "child.pid")
        let script = "import os, pathlib, signal, sys, time\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\npathlib.Path(sys.argv[1]).write_text(str(os.getpid()))\ntime.sleep(30)"
        let operation = Task {
            try await DesktopSetupCommand.run(URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", script, pidFile.path])
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !FileManager.default.fileExists(atPath: pidFile.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        operation.cancel()
        await #expect(throws: CancellationError.self) { try await operation.value }
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func runnerCancelledBeforeStartingDoesNotLaunchAChild() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let marker = fixture.root.appending(path: "must-not-exist")
        let operation = Task {
            try await DesktopSetupCommand.run(URL(fileURLWithPath: "/usr/bin/touch"), arguments: [marker.path])
        }
        operation.cancel()
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test(arguments: [false, true])
    func installIsIdempotentAndRemovalRestoresTheOriginalNativeOverride(previousNative: Bool) async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        fixture.environment = previousNative ? fixture.installation.executable.path : nil
        let integration = fixture.integration()
        #expect(try await integration.status(fixture.installation) == .missing)
        try await integration.install(fixture.installation)
        #expect(try await integration.status(fixture.installation) == .installed)
        #expect(fixture.environment == integration.launcher.path)
        let receipt = try Data(contentsOf: fixture.directory.appending(path: "installation.json"))
        let commands = fixture.commands.count
        try await integration.install(fixture.installation)
        #expect(try Data(contentsOf: fixture.directory.appending(path: "installation.json")) == receipt)
        #expect(!fixture.commands.dropFirst(commands).contains { ["setenv", "bootstrap", "bootout"].contains($0[0]) })
        try await integration.remove()
        #expect(fixture.environment == (previousNative ? fixture.installation.executable.path : nil))
        #expect(!fixture.loaded)
        #expect(!FileManager.default.fileExists(atPath: fixture.agent.path))
        #expect(!FileManager.default.fileExists(atPath: integration.launcher.path))
    }

    @Test func aForeignOverrideOrAgentIsNeverReplaced() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        fixture.environment = "/custom/codex"
        await #expect(throws: (any Error).self) { try await integration.install(fixture.installation) }
        #expect(fixture.environment == "/custom/codex")
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
        fixture.environment = nil
        try Data("unowned agent".utf8).write(to: fixture.agent)
        await #expect(throws: (any Error).self) { try await integration.install(fixture.installation) }
        #expect(try String(contentsOf: fixture.agent, encoding: .utf8) == "unowned agent")
        #expect(!fixture.loaded)
    }

    @Test func foreignChangesAfterSetupSuspendReadinessAndPreventDestructiveCleanup() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        try await integration.install(fixture.installation)
        fixture.environment = "/custom/new-codex"
        await #expect(throws: (any Error).self) { try await integration.status(fixture.installation) }
        await #expect(throws: (any Error).self) { try await integration.remove() }
        #expect(fixture.environment == "/custom/new-codex")
        #expect(fixture.loaded)
        fixture.environment = integration.launcher.path
        try Data("changed".utf8).write(to: integration.installedHelper)
        #expect(try await integration.status(fixture.installation) == .needsRepair)
        await #expect(throws: (any Error).self) { try await integration.remove() }
        #expect(try String(contentsOf: integration.installedHelper, encoding: .utf8) == "changed")
    }

    @Test func failedActivationRollsBackAndCanBeRetried() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        fixture.failBootstrap = true
        await #expect(throws: (any Error).self) { try await integration.install(fixture.installation) }
        #expect(fixture.environment == nil)
        #expect(!fixture.loaded)
        #expect(!FileManager.default.fileExists(atPath: fixture.agent.path))
        #expect(try await integration.status(fixture.installation) == .missing)
        try await integration.install(fixture.installation)
        #expect(try await integration.status(fixture.installation) == .installed)
    }

    @Test(arguments: [false, true])
    func cancelledActivationFinishesGuardedRollback(previousNative: Bool) async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        fixture.environment = previousNative ? fixture.installation.executable.path : nil
        fixture.beforeCommand = { arguments in
            try Task.checkCancellation()
            if arguments[0] == "bootstrap" {
                withUnsafeCurrentTask { $0?.cancel() }
                try Task.checkCancellation()
            }
        }
        let operation = Task { try await fixture.integration().install(fixture.installation) }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(fixture.environment == (previousNative ? fixture.installation.executable.path : nil))
        #expect(!fixture.loaded)
        #expect(!FileManager.default.fileExists(atPath: fixture.agent.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.appending(path: "installation.json").path))
    }

    @Test func missingOwnedFilesCanBeRepairedAndMissingNativeDoesNotPreventRemoval() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        try await integration.install(fixture.installation)
        try FileManager.default.removeItem(at: integration.installedHelper)
        #expect(try await integration.status(fixture.installation) == .needsRepair)
        try await integration.install(fixture.installation)
        #expect(try await integration.status(fixture.installation) == .installed)
        try FileManager.default.removeItem(at: fixture.installation.executable)
        #expect(try await integration.status(fixture.installation) == .needsRepair)
        try await integration.remove()
        #expect(fixture.environment == nil)
        #expect(!fixture.loaded)
    }

    @Test func intactFilesWithNoEnvironmentOrJobCanBeRepaired() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        fixture.environment = fixture.installation.executable.path
        let integration = fixture.integration()
        try await integration.install(fixture.installation)
        fixture.environment = nil
        fixture.loaded = false
        #expect(try await integration.status(fixture.installation) == .needsRepair)
        try await integration.install(fixture.installation)
        #expect(try await integration.status(fixture.installation) == .installed)
        try await integration.remove()
        #expect(fixture.environment == fixture.installation.executable.path)
    }

    @Test func movingTheNativeInstallationKeepsTheOriginalRestorationBaseline() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        fixture.environment = fixture.installation.executable.path
        try await integration.install(fixture.installation)
        let moved = DesktopInstallation(application: fixture.root.appending(path: "Moved.app"), executable: fixture.root.appending(path: "moved-native"))
        try FileManager.default.copyItem(at: fixture.installation.executable, to: moved.executable)
        #expect(try await integration.status(moved) == .needsRepair)
        try await integration.install(moved)
        #expect(try await integration.status(moved) == .installed)
        try await integration.remove()
        #expect(fixture.environment == fixture.installation.executable.path)
    }

    @Test(arguments: [false, true])
    func insecureGeneratedFilesNeverBecomeReady(agent: Bool) async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        try await integration.install(fixture.installation)
        let file = agent ? fixture.agent : integration.installedHelper
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
        await #expect(throws: (any Error).self) { try await integration.status(fixture.installation) }
        await #expect(throws: (any Error).self) { try await integration.remove() }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func foreignFileReplacementDuringFailedActivationIsPreserved() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        fixture.beforeCommand = { arguments in
            if arguments[0] == "bootstrap" { try Data("foreign replacement".utf8).write(to: fixture.agent) }
        }
        fixture.failBootstrap = true
        await #expect(throws: (any Error).self) { try await integration.install(fixture.installation) }
        #expect(try String(contentsOf: fixture.agent, encoding: .utf8) == "foreign replacement")
        #expect(FileManager.default.fileExists(atPath: fixture.directory.appending(path: "installation.json").path))
    }

    @Test func aForeignAgentAppearingBeforeActivationIsNeverAdopted() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        fixture.beforeCommand = { arguments in
            if arguments[0] == "print" { try Data("foreign late agent".utf8).write(to: fixture.agent) }
        }
        await #expect(throws: (any Error).self) { try await fixture.integration().install(fixture.installation) }
        #expect(try String(contentsOf: fixture.agent, encoding: .utf8) == "foreign late agent")
        #expect(fixture.environment == nil)
        #expect(!fixture.loaded)
        #expect(!fixture.commands.contains { ["setenv", "bootstrap", "bootout"].contains($0[0]) })
    }

    @Test func foreignFileReplacementDuringRemovalIsPreserved() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        try await integration.install(fixture.installation)
        fixture.beforeCommand = { arguments in
            if arguments[0] == "bootout" { try Data("foreign replacement".utf8).write(to: integration.installedHelper) }
        }
        await #expect(throws: (any Error).self) { try await integration.remove() }
        #expect(try String(contentsOf: integration.installedHelper, encoding: .utf8) == "foreign replacement")
        #expect(FileManager.default.fileExists(atPath: fixture.directory.appending(path: "installation.json").path))
    }

    @Test func symlinkedInstallLocationsAreRejected() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let elsewhere = fixture.root.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.directory, withDestinationURL: elsewhere)
        await #expect(throws: (any Error).self) { try await fixture.integration().install(fixture.installation) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
        #expect(fixture.environment == nil)
    }

    @Test func generatedLauncherKeepsItsPIDAndMetadataAndWorksWithoutCompanionResources() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        try await integration.install(fixture.installation)
        try FileManager.default.removeItem(at: fixture.helper)
        let result = try fixture.runLauncher(integration.launcher, arguments: ["app-server"])
        #expect(result.value["source"] as? String == "bridge")
        #expect(result.value["pid"] as? Int32 == result.pid)
        #expect(result.value["real"] as? String == fixture.installation.executable.path)
        #expect(result.value["binding"] as? String == "opaque native binding")
        #expect(result.value["force"] is NSNull)
    }

    @Test(arguments: ["version", "missing", "unreadable", "nonzero-version"])
    func unavailableBridgeExecutesTheOriginalNative(reason: String) async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        try await integration.install(fixture.installation)
        switch reason {
        case "version": try fixture.writeNative(version: "codex-cli future")
        case "nonzero-version": try fixture.writeNative(version: "codex-cli 0.174.0-alpha.17", versionExit: 1)
        case "unreadable": try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: integration.installedHelper.path)
        default: try FileManager.default.removeItem(at: integration.installedHelper)
        }
        let result = try fixture.runLauncher(integration.launcher, arguments: ["app-server", "--fixture"])
        #expect(result.value["source"] as? String == "native")
        #expect(result.value["pid"] as? Int32 == result.pid)
        #expect(result.value["args"] as? [String] == ["app-server", "--fixture"])
        #expect(result.value["cli"] as? String == fixture.installation.executable.path)
        #expect(result.value["binding"] as? String == "opaque native binding")
    }

    @Test func loginApplyAcceptsOwnedValuesAndPreservesForeignOverrides() async throws {
        let fixture = try IntegrationFixture()
        defer { fixture.removeFiles() }
        let integration = fixture.integration()
        fixture.environment = fixture.installation.executable.path
        try await integration.install(fixture.installation)
        let fake = fixture.root.appending(path: "fake-launchctl"), state = fixture.root.appending(path: "environment.json")
        let source = "#!/usr/bin/python3\nimport json, pathlib, sys\np = pathlib.Path('\(state.path)')\nv = json.loads(p.read_text())\nif sys.argv[1] == 'getenv':\n    if v['value'] is not None: print(v['value'])\nelse:\n    v['value'] = sys.argv[3]\n    p.write_text(json.dumps(v))\n"
        try Data(source.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let script = try String(contentsOf: integration.launcher, encoding: .utf8)
            .replacingOccurrences(of: "'/bin/launchctl'", with: "'\(fake.path)'")
        try Data(script.utf8).write(to: integration.launcher)
        for value in [nil, integration.launcher.path, fixture.installation.executable.path, "/foreign/codex"] as [String?] {
            try JSONSerialization.data(withJSONObject: ["value": value as Any? ?? NSNull()]).write(to: state)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [integration.launcher.path, "--apply-environment"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            let accepted = value != "/foreign/codex"
            #expect(process.terminationStatus == (accepted ? 0 : 1))
            let updated = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: state)) as? [String: Any])
            #expect(updated["value"] as? String == (accepted ? integration.launcher.path : value))
        }
    }
}

@MainActor
private final class IntegrationFixture {
    let root = URL(fileURLWithPath: "/private/tmp").appending(path: "desktop-integration-\(UUID())")
    var directory: URL { root.appending(path: "private setup") }
    var agent: URL { root.appending(path: "launch-agent.plist") }
    var helper: URL { root.appending(path: "resource.py") }
    var installation: DesktopInstallation { DesktopInstallation(application: root.appending(path: "Codex.app"), executable: root.appending(path: "native 'codex'")) }
    var environment: String?
    var loaded = false
    var failBootstrap = false
    var commands: [[String]] = []
    var beforeCommand: (([String]) throws -> Void)?

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try writeNative(version: "codex-cli 0.174.0-alpha.17")
        try Data((Self.outputScript(source: "bridge") + "\n").utf8).write(to: helper)
    }

    func removeFiles() { try? FileManager.default.removeItem(at: root) }

    func integration() -> DesktopIntegration {
        DesktopIntegration(directory: directory, agent: agent, helper: helper, domain: "gui/fixture") { [self] arguments in
            commands.append(arguments)
            try beforeCommand?(arguments)
            switch arguments[0] {
            case "getenv": return (0, environment.map { $0 + "\n" } ?? "")
            case "print": return (loaded ? 0 : 113, "\tpath = \(agent.path)\n\tprogram = /usr/bin/python3\n\targuments = {\n\t\t/usr/bin/python3\n\t\t\(directory.appending(path: "codex").path)\n\t\t--apply-environment\n\t}\n")
            case "setenv": environment = arguments[2]
            case "unsetenv": environment = nil
            case "bootstrap":
                if failBootstrap { failBootstrap = false; return (5, "") }
                loaded = true
            case "bootout": loaded = false
            default: Issue.record("Unexpected launchctl operation: \(arguments)")
            }
            return (0, "")
        }
    }

    func writeNative(version: String, versionExit: Int = 0) throws {
        let source = "#!/usr/bin/python3\nimport sys\nif sys.argv[1:] == ['--version']:\n    print('\(version)')\n    sys.exit(\(versionExit))\n" + Self.outputScript(source: "native") + "\n"
        try Data(source.utf8).write(to: installation.executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installation.executable.path)
    }

    private static func outputScript(source: String) -> String {
        "import json, os, sys\nprint(json.dumps({'source':'\(source)', 'pid':os.getpid(), 'real':os.environ.get('CODEX_SWITCHER_REAL_CLI'), 'cli':os.environ.get('CODEX_CLI_PATH'), 'binding':os.environ.get('SWITCHER_FIXTURE_BINDING'), 'force':os.environ.get('FORCE_CLI'), 'args':sys.argv[1:]}))"
    }

    func runLauncher(_ launcher: URL, arguments: [String]) throws -> (value: [String: Any], pid: Int32) {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [launcher.path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "SWITCHER_FIXTURE_BINDING": "opaque native binding"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return (try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any]), process.processIdentifier)
    }
}
