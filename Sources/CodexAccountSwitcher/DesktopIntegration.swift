import CryptoKit
import Foundation

@MainActor
struct DesktopIntegration {
    typealias Launchctl = ([String]) async throws -> (status: Int32, output: String)
    static let environmentKey = "CODEX_CLI_PATH"
    static let label = "com.broskilabz.codex-account-switcher.environment"

    let directory: URL
    let agent: URL
    let helper: URL
    let domain: String
    private let launchctl: Launchctl

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Codex Automatic Account Switcher/desktop-integration"),
         agent: URL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents/\(Self.label).plist"),
         helper: URL = LiveRuntimeConnection.helper, domain: String = "gui/\(getuid())",
         launchctl: @escaping Launchctl = Self.runLaunchctl) {
        self.directory = directory
        self.agent = agent
        self.helper = helper
        self.domain = domain
        self.launchctl = launchctl
    }

    var launcher: URL { directory.appending(path: "codex") }
    var installedHelper: URL { directory.appending(path: "codex_bridge.py") }
    private var receipt: URL { directory.appending(path: "installation.json") }

    private struct Receipt: Codable {
        var version = 1
        let native: String
        let previousValue: String?
        let launcherHash: String
        let helperHash: String
        let agentHash: String
    }

    func status(_ installation: DesktopInstallation) async throws -> DesktopIntegrationStatus {
        try validatePaths()
        guard let record = try readReceipt() else {
            guard !FileManager.default.fileExists(atPath: agent.path), !(try await isLoaded()) else { throw conflict() }
            return .missing
        }
        try await checkEnvironment(record)
        guard record.native == installation.executable.path,
              FileManager.default.isExecutableFile(atPath: record.native),
              try ownedFilesMatch(record),
              record.helperHash == Self.hash(try Data(contentsOf: helper)),
              record.launcherHash == Self.hash(try launcherData(native: record.native, previous: record.previousValue)),
              record.agentHash == Self.hash(try agentData()),
              FileManager.default.isExecutableFile(atPath: launcher.path),
              FileManager.default.isReadableFile(atPath: installedHelper.path),
              try await environmentValue() == launcher.path,
              try await isLoaded() else { return .needsRepair }
        return .installed
    }

    func install(_ installation: DesktopInstallation) async throws {
        try validatePaths()
        let oldReceipt = try readReceipt()
        let oldReceiptBytes = try contents(receipt)
        let currentValue = try await environmentValue()
        if let oldReceipt {
            try checkEnvironment(oldReceipt, current: currentValue)
            guard try ownedFilesMatch(oldReceipt, allowMissing: true) else { throw conflict() }
            if try await status(installation) == .installed { return }
        } else {
            guard !FileManager.default.fileExists(atPath: agent.path), !(try await isLoaded()),
                  [launcher, installedHelper].allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }),
                  currentValue == nil || currentValue == installation.executable.path else { throw conflict() }
        }
        let previous = if let oldReceipt { oldReceipt.previousValue } else { currentValue }
        let helperBytes = try Data(contentsOf: helper)
        let launcherBytes = try launcherData(native: installation.executable.path, previous: previous)
        let agentBytes = try agentData()
        let record = Receipt(native: installation.executable.path, previousValue: previous,
            launcherHash: Self.hash(launcherBytes), helperHash: Self.hash(helperBytes), agentHash: Self.hash(agentBytes))
        let files = [launcher, installedHelper, agent, receipt]
        let originals = try files.map(contents)
        let replacements = [launcherBytes, helperBytes, agentBytes, try JSONEncoder().encode(record)]
        let wasLoaded = try await isLoaded()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        var changedFiles = false
        var changedJob = false
        do {
            if wasLoaded {
                guard let oldReceipt, try ownedFilesMatch(oldReceipt, allowMissing: true),
                      try contents(agent).map(Self.hash) == oldReceipt.agentHash else { throw conflict() }
                changedJob = true
                try await command(["bootout", "\(domain)/\(Self.label)"])
            }
            try validatePaths()
            guard try files.map(contents) == originals else { throw conflict() }
            if let oldReceipt {
                guard try contents(receipt) == oldReceiptBytes, try ownedFilesMatch(oldReceipt, allowMissing: true) else { throw conflict() }
            } else {
                guard try files.allSatisfy({ try contents($0) == nil }) else { throw conflict() }
            }
            changedFiles = true
            try write(helperBytes, to: installedHelper, permissions: 0o600)
            try write(launcherBytes, to: launcher, permissions: 0o700)
            try write(agentBytes, to: agent, permissions: 0o600)
            try write(replacements[3], to: receipt, permissions: 0o600)
            guard try await environmentValue() == currentValue else { throw conflict() }
            try await command(["setenv", Self.environmentKey, launcher.path])
            try await command(["bootstrap", domain, agent.path])
            guard try await status(installation) == .installed else {
                throw DesktopSetupError.message("The automatic-switching setup could not be verified.")
            }
        } catch {
            // Restore only values this installation still owns.
            let originalError = error
            guard changedFiles || changedJob else { throw originalError }
            do {
                // Cleanup must finish even when the installing task was cancelled.
                try await Task {
                    try validatePaths()
                    guard try files.indices.allSatisfy({ index in
                        let current = try contents(files[index])
                        return current == nil || current == replacements[index] || current == originals[index]
                    }) else { throw conflict() }
                    if try await isLoaded() {
                        guard try contents(agent) == agentBytes else { throw conflict() }
                        try await command(["bootout", "\(domain)/\(Self.label)"])
                    }
                    if try await environmentValue() == launcher.path { try await restoreEnvironment(currentValue) }
                    for (index, file) in files.enumerated() {
                        try validatePaths()
                        let current = try contents(file), original = originals[index]
                        guard current == nil || current == replacements[index] || current == original else { throw conflict() }
                        if let original { try write(original, to: file, permissions: file == launcher ? 0o700 : 0o600) }
                        else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                    }
                    if wasLoaded { try await command(["bootstrap", domain, agent.path]) }
                }.value
            } catch {
                throw DesktopSetupError.message("Setup did not finish and cleanup needs attention. Automatic switching is paused; run setup again.")
            }
            throw originalError
        }
    }

    func remove() async throws {
        try validatePaths()
        guard let record = try readReceipt() else {
            guard !FileManager.default.fileExists(atPath: agent.path), !(try await isLoaded()) else { throw conflict() }
            return
        }
        let receiptBytes = try contents(receipt)
        guard try ownedFilesMatch(record, allowMissing: true) else { throw conflict() }
        let current = try await environmentValue()
        try checkEnvironment(record, current: current)
        if try await isLoaded() {
            guard try ownedFilesMatch(record, allowMissing: true),
                  try contents(agent).map(Self.hash) == record.agentHash else { throw conflict() }
            try await command(["bootout", "\(domain)/\(Self.label)"])
        }
        guard try await environmentValue() == current else { throw conflict() }
        try validatePaths()
        guard try ownedFilesMatch(record, allowMissing: true), try contents(receipt) == receiptBytes else { throw conflict() }
        if current == launcher.path { try await restoreEnvironment(record.previousValue) }
        guard !(try await isLoaded()) else { throw conflict() }
        try validatePaths()
        guard try ownedFilesMatch(record, allowMissing: true), try contents(receipt) == receiptBytes else { throw conflict() }
        for (file, expectedHash) in [(agent, record.agentHash), (launcher, record.launcherHash), (installedHelper, record.helperHash)] {
            try validatePaths()
            guard let bytes = try contents(file) else { continue }
            guard Self.hash(bytes) == expectedHash else { throw conflict() }
            try FileManager.default.removeItem(at: file)
        }
        guard try contents(receipt) == receiptBytes else { throw conflict() }
        try FileManager.default.removeItem(at: receipt)
    }

    private func readReceipt() throws -> Receipt? {
        guard FileManager.default.fileExists(atPath: receipt.path) else { return nil }
        guard let record = try? JSONDecoder().decode(Receipt.self, from: Data(contentsOf: receipt)),
              record.version == 1, record.native.hasPrefix("/"),
              record.previousValue == nil || record.previousValue?.hasPrefix("/") == true else { throw conflict() }
        return record
    }

    private func checkEnvironment(_ record: Receipt, current: String?) throws {
        guard current == nil || current == launcher.path || current == record.previousValue else { throw conflict() }
    }

    private func checkEnvironment(_ record: Receipt) async throws {
        try checkEnvironment(record, current: await environmentValue())
    }

    private func ownedFilesMatch(_ record: Receipt, allowMissing: Bool = false) throws -> Bool {
        try [(launcher, record.launcherHash), (installedHelper, record.helperHash), (agent, record.agentHash)].allSatisfy { file, hash in
            if !FileManager.default.fileExists(atPath: file.path) { return allowMissing }
            return Self.hash(try Data(contentsOf: file)) == hash
        }
    }

    private func contents(_ file: URL) throws -> Data? {
        FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    }

    private func validatePaths() throws {
        for file in [directory, agent, launcher, installedHelper, receipt] {
            var cursor = file
            while cursor.path != "/" {
                if let attributes = try? FileManager.default.attributesOfItem(atPath: cursor.path),
                   attributes[.type] as? FileAttributeType == .typeSymbolicLink { throw conflict() }
                cursor.deleteLastPathComponent()
            }
            if file != directory, let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) {
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                      ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o022 == 0 else { throw conflict() }
            }
        }
        if FileManager.default.fileExists(atPath: directory.path) {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o077 == 0 else { throw conflict() }
        }
    }

    private func environmentValue() async throws -> String? {
        let result = try await launchctl(["getenv", Self.environmentKey])
        guard result.status == 0 else { throw DesktopSetupError.message("The macOS launch environment could not be read.") }
        let value = result.output.hasSuffix("\n") ? String(result.output.dropLast()) : result.output
        // launchctl cannot distinguish an absent value from an empty one; both restore as unset.
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }

    private func isLoaded() async throws -> Bool {
        let result = try await launchctl(["print", "\(domain)/\(Self.label)"])
        guard result.status == 0 else { return false }
        let lines = result.output.components(separatedBy: "\n")
        guard lines.contains("\tpath = \(agent.path)"), lines.contains("\tprogram = /usr/bin/python3"),
              let start = lines.firstIndex(of: "\targuments = {"),
              let end = lines[(start + 1)...].firstIndex(of: "\t}"),
              Array(lines[(start + 1)..<end]) == ["\t\t/usr/bin/python3", "\t\t\(launcher.path)", "\t\t--apply-environment"] else { throw conflict() }
        return true
    }

    private func command(_ arguments: [String]) async throws {
        guard try await launchctl(arguments).status == 0 else {
            throw DesktopSetupError.message("macOS could not update the automatic-switching setup. Codex was left open.")
        }
    }

    private func restoreEnvironment(_ value: String?) async throws {
        if let value { try await command(["setenv", Self.environmentKey, value]) }
        else { try await command(["unsetenv", Self.environmentKey]) }
    }

    private func agentData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["Label": Self.label,
            "ProgramArguments": ["/usr/bin/python3", launcher.path, "--apply-environment"], "RunAtLoad": true], format: .xml, options: 0)
    }

    func launcherData(native: String, previous: String?) throws -> Data {
        func literal(_ value: String) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        let source = """
        #!/usr/bin/python3
        import os, runpy, subprocess, sys
        real = \(try literal(native))
        launcher = \(try literal(launcher.path))
        bridge = \(try literal(installedHelper.path))
        previous = \(try previous.map(literal) ?? "None")
        if sys.argv[1:] == ['--apply-environment']:
            result = subprocess.run(['/bin/launchctl', 'getenv', 'CODEX_CLI_PATH'], capture_output=True, text=True, timeout=5)
            current = result.stdout[:-1] if result.stdout.endswith('\\n') else result.stdout
            if result.returncode or (current.strip() and current not in (launcher, previous)) or not os.path.isfile(real):
                sys.exit(1)
            sys.exit(subprocess.run(['/bin/launchctl', 'setenv', 'CODEX_CLI_PATH', launcher], timeout=5).returncode)
        try:
            result = subprocess.run([real, '--version'], capture_output=True, text=True, timeout=5)
            version = result.stdout.strip() if result.returncode == 0 else ''
        except (OSError, subprocess.TimeoutExpired):
            version = ''
        if version != 'codex-cli 0.174.0-alpha.17' or not os.path.isfile(bridge) or not os.access(bridge, os.R_OK):
            os.environ['CODEX_CLI_PATH'] = real
            os.execve(real, [real] + sys.argv[1:], os.environ)
        os.environ['CODEX_SWITCHER_REAL_CLI'] = real
        runpy.run_path(bridge, run_name='__main__')
        """
        return Data((source + "\n").utf8)
    }

    private func write(_ data: Data, to file: URL, permissions: Int) throws {
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
    }

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func conflict() -> DesktopSetupError {
        .message("A custom Codex launch override or changed setup file is in use. It was left unchanged. Remove the custom override before running setup.")
    }

    static func runLaunchctl(_ arguments: [String]) async throws -> (status: Int32, output: String) {
        do { return try await DesktopSetupCommand.run(URL(fileURLWithPath: "/bin/launchctl"), arguments: arguments) }
        catch DesktopSetupCommand.Failure.timedOut {
            throw DesktopSetupError.message("The macOS setup operation timed out.")
        }
    }
}

enum DesktopSetupCommand {
    enum Failure: Error { case timedOut }

    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); defer { lock.unlock() }; cancelled = true }
        func check() throws {
            lock.lock(); defer { lock.unlock() }
            if cancelled { throw CancellationError() }
        }
    }

    static func run(_ executable: URL, arguments: [String], timeout: Duration = .seconds(5)) async throws -> (status: Int32, output: String) {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try execute(executable, arguments: arguments, timeout: timeout, cancellation: cancellation) })
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    private static func execute(_ executable: URL, arguments: [String], timeout: Duration, cancellation: Cancellation) throws -> (status: Int32, output: String) {
        try cancellation.check()
        let process = Process(), output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        defer {
            try? output.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()
        }
        let descriptor = output.fileHandleForReading.fileDescriptor
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do {
            try process.run()
            while true {
                try cancellation.check()
                guard ContinuousClock.now < deadline else { throw Failure.timedOut }
                let running = process.isRunning
                let count = read(descriptor, &buffer, buffer.count)
                if count > 0 { bytes.append(buffer, count: count) }
                else if count < 0 {
                    if errno == EINTR { continue }
                    guard errno == EAGAIN else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                }
                if !running, count <= 0 {
                    // waitUntilExit polls a thread's run loop and can hang after an async thread hop.
                    return (process.terminationStatus, String(decoding: bytes, as: UTF8.self))
                }
                if count <= 0 { Thread.sleep(forTimeInterval: 0.01) }
            }
        } catch {
            if process.isRunning {
                process.terminate()
                var stopDeadline = ContinuousClock.now.advanced(by: .milliseconds(100))
                while process.isRunning, ContinuousClock.now < stopDeadline { Thread.sleep(forTimeInterval: 0.005) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                stopDeadline = ContinuousClock.now.advanced(by: .milliseconds(100))
                while process.isRunning, ContinuousClock.now < stopDeadline { Thread.sleep(forTimeInterval: 0.005) }
                guard !process.isRunning else {
                    throw DesktopSetupError.message("A macOS setup operation could not be stopped. Try setup again.")
                }
            }
            throw error
        }
    }
}
