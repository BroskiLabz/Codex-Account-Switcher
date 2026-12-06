import Foundation
import Darwin
import SwitcherCore

struct LiveRuntimeConnection: RuntimeAccountSwitching {
    static var helper: URL {
        let name = "CodexAccountSwitcher_CodexAccountSwitcher.bundle"
        for base in [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap({ $0 }) {
            if let url = Bundle(url: base.appending(path: name))?.url(forResource: "codex_bridge", withExtension: "py") {
                return url
            }
        }
        return Bundle.module.url(forResource: "codex_bridge", withExtension: "py")!
    }

    func prepare(profileHome: URL) async throws { _ = try await command("prepare", params: ["profileHome": profileHome.path]) }
    func release() async throws { _ = try await command("release") }

    func select(profileHome: URL, expectedAccountID: String) async throws {
        let value = try await command("select", params: ["profileHome": profileHome.path])
        guard case let .array(results) = value, !results.isEmpty,
              results.allSatisfy({ $0.objectValue?["accountID"]?.stringValue == expectedAccountID }) else {
            throw CodexClientError.identityUnavailable
        }
    }

    func command(_ method: String, params: [String: String] = [:]) async throws -> JSONValue {
        let input = try JSONSerialization.data(withJSONObject: ["method": method, "params": params])
        let helper = Self.helper
        let output = try await Task.detached {
            let process = Process()
            let stdin = Pipe(), stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [helper.path, "--control"]
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 55) {
                if process.isRunning { process.terminate() }
            }
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
            let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CodexClientError.connectionClosed }
            return bytes
        }.value
        let result = try JSONDecoder().decode(JSONValue.self, from: output)
        if let error = result.objectValue?["error"]?.stringValue {
            throw CodexClientError.remoteError(code: nil, message: error)
        }
        guard let value = result.objectValue?["result"] else { throw CodexClientError.malformedResponse }
        return value
    }
}
