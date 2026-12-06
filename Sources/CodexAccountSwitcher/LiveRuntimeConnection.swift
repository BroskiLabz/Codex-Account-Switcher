import Foundation
import Darwin
import SwitcherCore

private final class ControlProcess: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var cancelled = false

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        try process.run()
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if process.isRunning { process.terminate() }
    }
}

private extension JSONValue {
    var foundationValue: Any {
        switch self {
        case let .object(value): value.mapValues(\.foundationValue)
        case let .array(value): value.map(\.foundationValue)
        case let .string(value): value
        case let .number(value): value
        case let .bool(value): value
        case .null: NSNull()
        }
    }
}

actor LiveRuntimeConnection: RuntimeAccountSwitching {
    static var helper: URL {
        let name = "CodexAccountSwitcher_CodexAccountSwitcher.bundle"
        for base in [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap({ $0 }) {
            if let url = Bundle(url: base.appending(path: name))?.url(forResource: "codex_bridge", withExtension: "py") {
                return url
            }
        }
        return Bundle.module.url(forResource: "codex_bridge", withExtension: "py")!
    }

    private let activeHome: URL
    private let controlHelper: URL
    private var lease: JSONValue?
    private var transactionID: String?
    private var selected = false

    init(activeHome: URL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"),
         controlHelper: URL = LiveRuntimeConnection.helper) {
        self.activeHome = activeHome
        self.controlHelper = controlHelper
    }

    func prepare(profileHome: URL) async throws {
        if transactionID != nil { try await cancelTransaction() }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        transactionID = id
        do {
            lease = try await command("prepare", values: ["profileHome": .string(profileHome.path), "transactionID": .string(id)])
            guard lease?.objectValue?["transactionID"]?.stringValue == id else { throw RuntimeSwitchError.indeterminate }
            try Task.checkCancellation()
        } catch {
            let original = error
            do { try await cancelTransaction() } catch { throw RuntimeSwitchError.indeterminate }
            throw original
        }
    }

    func select(profileHome: URL, expectedAccountID: String) async throws {
        guard let lease else { throw RuntimeSwitchError.indeterminate }
        let value = try await command("select", values: ["lease": lease, "profileHome": .string(profileHome.path)])
        guard case let .array(results) = value, !results.isEmpty,
              results.allSatisfy({ $0.objectValue?["accountID"]?.stringValue == expectedAccountID }) else {
            throw RuntimeSwitchError.indeterminate
        }
        selected = true
    }

    func release() async throws {
        guard transactionID != nil else { return }
        guard let lease, selected else { try await cancelTransaction(); return }
        _ = try await command("complete", values: ["lease": lease, "activeHome": .string(activeHome.path)], cancellationSensitive: false)
        self.lease = nil
        transactionID = nil
        selected = false
    }

    private func cancelTransaction() async throws {
        guard let transactionID else { return }
        var values: [String: JSONValue] = ["transactionID": .string(transactionID), "activeHome": .string(activeHome.path)]
        if let lease { values["lease"] = lease }
        _ = try await command("cancel", values: values, cancellationSensitive: false)
        lease = nil
        self.transactionID = nil
        selected = false
    }

    func command(_ method: String, params: [String: String] = [:]) async throws -> JSONValue {
        try await command(method, values: params.mapValues(JSONValue.string))
    }

    private func command(_ method: String, values: [String: JSONValue], cancellationSensitive: Bool = true) async throws -> JSONValue {
        let input = try JSONSerialization.data(withJSONObject: ["method": method, "params": values.mapValues(\.foundationValue)])
        let helper = controlHelper
        let control = ControlProcess()
        let operation = Task.detached {
            let process = control.process
            let stdin = Pipe(), stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [helper.path, "--control"]
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try control.start()
            DispatchQueue.global().asyncAfter(deadline: .now() + (method == "status" ? 4 : 135)) { control.cancel() }
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
            let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw RuntimeSwitchError.indeterminate }
            return bytes
        }
        let output = try await withTaskCancellationHandler {
            try await operation.value
        } onCancel: {
            if cancellationSensitive { control.cancel() }
        }
        let result = try JSONDecoder().decode(JSONValue.self, from: output)
        if let error = result.objectValue?["error"]?.objectValue {
            switch error["code"]?.stringValue {
            case "indeterminate", "expired": throw RuntimeSwitchError.indeterminate
            case "identityMismatch": throw RuntimeSwitchError.credentialChanged
            default: throw CodexClientError.remoteError(code: nil, message: error["message"]?.stringValue ?? "The connected runtime is unavailable.")
            }
        }
        guard let value = result.objectValue?["result"] else { throw RuntimeSwitchError.indeterminate }
        return value
    }
}
