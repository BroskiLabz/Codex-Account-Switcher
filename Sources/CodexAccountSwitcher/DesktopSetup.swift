import AppKit
import Foundation
import SwitcherCore
import UniformTypeIdentifiers

struct DesktopInstallation: Equatable, Sendable {
    static let bundleID = "com.openai.codex"
    let application: URL
    let executable: URL

    static func find(in candidates: [URL]) throws -> Self {
        for application in candidates {
            guard Bundle(url: application)?.bundleIdentifier == bundleID else { continue }
            for relative in ["Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "Contents/Resources/codex"] {
                let executable = application.appending(path: relative)
                if FileManager.default.isExecutableFile(atPath: executable.path) {
                    return Self(application: application.resolvingSymlinksInPath(), executable: executable.resolvingSymlinksInPath())
                }
            }
        }
        throw DesktopSetupError.message("Codex could not be found. Choose the installed Codex application to continue.")
    }
}

enum DesktopConnectionState: Equatable {
    case restartRequired, waitingForCodex, connecting, ready, failed(String)

    var isReady: Bool { self == .ready }
    var isConnecting: Bool { self == .connecting }
    var message: String {
        switch self {
        case .restartRequired: "Restart Codex to connect automatic account switching."
        case .waitingForCodex: "Setup saved. Open Codex normally to connect."
        case .connecting: "Connecting to Codex…"
        case .ready: "Connected. Automatic switching can run when enabled."
        case let .failed(message): message
        }
    }
}

enum DesktopSetupError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(value) = self { value } else { nil } }
}

enum DesktopIntegrationStatus: Equatable {
    case missing, installed, needsRepair
}

enum DesktopRuntimeReadiness {
    static func matches(_ status: JSONValue, desktopPID: Int32, profile: AccountProfile, activeHome: URL) -> Bool {
        guard let userID = profile.userID, !userID.isEmpty,
              let accountID = profile.accountID, !accountID.isEmpty,
              case let .array(runtimes) = status else { return false }
        let related = runtimes.compactMap(\.objectValue).filter { value in
            if value["parentPID"]?.intValue == Int(desktopPID) { return true }
            guard let ancestry = value["ancestorPIDs"], case let .array(ancestors) = ancestry else { return false }
            return ancestors.contains { $0.intValue == Int(desktopPID) }
        }
        let home = activeHome.resolvingSymlinksInPath().standardizedFileURL.path
        return !related.isEmpty && related.allSatisfy { value in
            guard value["protocolVersion"]?.intValue == 2,
                  let runtimeID = value["runtimeID"]?.stringValue, !runtimeID.isEmpty,
                  value["nativePID"]?.intValue.map({ $0 > 0 }) == true,
                  value["runtimeVersion"]?.stringValue == "0.174.0-alpha.17",
                  value["providerPreserving"]?.boolValue == true,
                  value["initialized"]?.boolValue == true,
                  value["canSwitch"]?.boolValue == true,
                  value["identityKnown"]?.boolValue == true,
                  value["accountID"]?.stringValue == accountID,
                  value["userID"]?.stringValue == userID,
                  let path = value["activeHome"]?.stringValue else { return false }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path == home
        }
    }
}

@MainActor
protocol DesktopSetupSystem {
    func discover(selectedApplication: URL?) throws -> DesktopInstallation
    func preflight(_ installation: DesktopInstallation) async throws
    func integrationStatus(_ installation: DesktopInstallation) async throws -> DesktopIntegrationStatus
    func installIntegration(_ installation: DesktopInstallation) async throws
    func removeIntegration() async throws
    func runningPID(_ installation: DesktopInstallation) -> Int32?
    func approveRestart(recovery: Bool) -> Bool
    func quit(_ installation: DesktopInstallation) async throws
    func launch(_ installation: DesktopInstallation) async throws -> Int32
}

@MainActor
final class DesktopSetupCoordinator {
    private(set) var state: DesktopConnectionState = .restartRequired { didSet { onChange?() } }
    var onChange: (() -> Void)?
    private let system: any DesktopSetupSystem
    private let readiness: (Int32, AccountProfile) async throws -> Bool
    private let timeout: Duration
    private var installation: DesktopInstallation?
    private var generation = 0

    init(system: any DesktopSetupSystem, timeout: Duration = .seconds(20),
         readiness: @escaping (Int32, AccountProfile) async throws -> Bool) {
        self.system = system
        self.timeout = timeout
        self.readiness = readiness
    }

    func connect(profile: AccountProfile?, selectedApplication: URL? = nil) async {
        guard !state.isConnecting else { return }
        generation += 1
        do {
            guard let profile else {
                throw DesktopSetupError.message("Register your current account before connecting Codex.")
            }
            state = .connecting
            let target = try system.discover(selectedApplication: selectedApplication)
            try await system.preflight(target)
            installation = target
            let status = try await system.integrationStatus(target)
            if let pid = system.runningPID(target),
               (try? await readiness(pid, profile)) == true, system.runningPID(target) == pid {
                if status == .installed { state = .ready; return }
                try Task.checkCancellation()
                try await system.installIntegration(target)
                try Task.checkCancellation()
                if system.runningPID(target) == pid,
                   (try? await readiness(pid, profile)) == true, system.runningPID(target) == pid {
                    state = .ready
                    return
                }
            }
            if system.runningPID(target) != nil {
                guard system.approveRestart(recovery: false) else { state = .restartRequired; return }
            }
            try Task.checkCancellation()
            try await system.installIntegration(target)
            try Task.checkCancellation()
            if system.runningPID(target) != nil { try await system.quit(target) }
            try Task.checkCancellation()
            let pid = try await system.launch(target)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            repeat {
                try Task.checkCancellation()
                let ready = (try? await readiness(pid, profile)) == true
                guard system.runningPID(target) == pid else {
                    throw DesktopSetupError.message("Codex stopped before the connection was ready. Open Codex normally to recover.")
                }
                if ready { state = .ready; return }
                try await Task.sleep(for: .milliseconds(200))
            } while clock.now < deadline
            throw DesktopSetupError.message("Codex opened, but automatic switching could not connect. You can retry setup or open Codex normally.")
        } catch is CancellationError {
            state = .restartRequired
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func refresh(profile: AccountProfile?) async {
        guard !state.isConnecting else { return }
        guard let profile else { state = .restartRequired; return }
        let checkedGeneration = generation
        do {
            let target = try installation ?? system.discover(selectedApplication: nil)
            let status = try await system.integrationStatus(target)
            guard generation == checkedGeneration else { return }
            guard status == .installed else {
                state = status == .missing ? .restartRequired : .failed("The automatic-switching setup needs repair. Run setup again before switching accounts.")
                return
            }
            guard let pid = system.runningPID(target) else { state = .waitingForCodex; return }
            installation = target
            let ready = try await readiness(pid, profile)
            guard generation == checkedGeneration else { return }
            guard system.runningPID(target) == pid else { state = .restartRequired; return }
            if ready { state = .ready }
            else if state.isReady { state = .restartRequired }
        } catch {
            guard generation == checkedGeneration else { return }
            state = .failed(error.localizedDescription)
        }
    }

    func openNormally() async {
        guard !state.isConnecting else { return }
        generation += 1
        state = .connecting
        do {
            let target = installation ?? (try? system.discover(selectedApplication: nil))
            if let target, system.runningPID(target) != nil {
                guard system.approveRestart(recovery: true) else { state = .restartRequired; return }
            }
            try Task.checkCancellation()
            try await system.removeIntegration()
            guard let target else {
                state = .failed("Setup was removed. Codex could not be found; open it normally or choose its installed application.")
                return
            }
            try Task.checkCancellation()
            if system.runningPID(target) != nil { try await system.quit(target) }
            try Task.checkCancellation()
            _ = try await system.launch(target)
            state = .restartRequired
        } catch { state = .failed(error.localizedDescription) }
    }
}

@MainActor
struct LiveDesktopSetupSystem: DesktopSetupSystem {
    private let integration = DesktopIntegration()

    func integrationStatus(_ installation: DesktopInstallation) async throws -> DesktopIntegrationStatus {
        try await integration.status(installation)
    }

    func installIntegration(_ installation: DesktopInstallation) async throws {
        try await integration.install(installation)
    }

    func removeIntegration() async throws { try await integration.remove() }

    func discover(selectedApplication: URL?) throws -> DesktopInstallation {
        if let selectedApplication { return try DesktopInstallation.find(in: [selectedApplication]) }
        let workspace = NSWorkspace.shared
        let candidates = [workspace.urlForApplication(withBundleIdentifier: DesktopInstallation.bundleID)]
            + NSRunningApplication.runningApplications(withBundleIdentifier: DesktopInstallation.bundleID).map(\.bundleURL)
            + [URL(fileURLWithPath: "/Applications/Codex.app"), URL(fileURLWithPath: "/Applications/ChatGPT.app"),
               FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/Codex.app"),
               FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/ChatGPT.app")]
        return try DesktopInstallation.find(in: candidates.compactMap { $0 })
    }

    func preflight(_ installation: DesktopInstallation) async throws {
        let version = try await Self.output(installation.executable, arguments: ["--version"])
        guard version.trimmingCharacters(in: .whitespacesAndNewlines) == "codex-cli 0.174.0-alpha.17" else {
            throw DesktopSetupError.message("This Codex version has not been verified for automatic switching. Codex was left unchanged.")
        }
        _ = try await Self.output(URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", "import sys; assert sys.version_info >= (3, 9)"])
        guard FileManager.default.isReadableFile(atPath: LiveRuntimeConnection.helper.path) else {
            throw DesktopSetupError.message("The connection helper is missing. Rebuild or reinstall the switcher.")
        }
    }

    func runningPID(_ installation: DesktopInstallation) -> Int32? {
        NSRunningApplication.runningApplications(withBundleIdentifier: DesktopInstallation.bundleID)
            .first(where: { $0.bundleURL?.standardizedFileURL == installation.application.standardizedFileURL })?.processIdentifier
    }

    func approveRestart(recovery: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = recovery ? "Restart Codex without automatic switching?" : "Restart Codex to enable automatic switching?"
        alert.informativeText = "Finish any running tasks before restarting. Codex will be asked to quit normally; it will not be force-quit."
        alert.addButton(withTitle: "Restart Codex")
        alert.addButton(withTitle: "Later")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func quit(_ installation: DesktopInstallation) async throws {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: DesktopInstallation.bundleID)
            .filter { $0.bundleURL?.standardizedFileURL == installation.application.standardizedFileURL }
        for application in applications where !application.isTerminated {
            guard application.terminate() else { throw DesktopControllerError.quitRequestFailed }
        }
        try await DesktopQuitWaiter().wait { await MainActor.run { runningPID(installation) != nil } }
    }

    func launch(_ installation: DesktopInstallation) async throws -> Int32 {
        let configuration = NSWorkspace.OpenConfiguration()
        let application = try await NSWorkspace.shared.openApplication(at: installation.application, configuration: configuration)
        return application.processIdentifier
    }

    private static func output(_ executable: URL, arguments: [String]) async throws -> String {
        try await Task.detached {
            let process = Process(), output = Pipe()
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() }
            catch { throw DesktopSetupError.message("A required Codex connection component could not start. Check that Python 3.9 or later and Codex are installed.") }
            let deadline = Date().addingTimeInterval(5)
            while process.isRunning, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            if process.isRunning {
                process.terminate()
                try await Task.sleep(for: .milliseconds(100))
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                throw DesktopSetupError.message("The Codex connection preflight timed out. Codex was left unchanged.")
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw DesktopSetupError.message("The Codex connection preflight failed. Check Python and Codex before trying again.")
            }
            return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }.value
    }
}
