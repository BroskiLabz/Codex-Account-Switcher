import Foundation
import Testing
import SwitcherCore
@testable import CodexAccountSwitcher

struct LiveRuntimeConnectionTests {
    @Test func nestedLeaseRoundTripsThroughThePythonControlBoundary() async throws {
        let fixture = try RuntimeControlFixture()
        defer { fixture.clean() }
        let runtime = LiveRuntimeConnection(activeHome: fixture.home, controlHelper: fixture.helper)
        let status = try await runtime.command("status")
        guard case let .array(rows) = status else { Issue.record("Expected runtime status"); return }
        #expect(rows.first?.objectValue?["protocolVersion"]?.intValue == 2)
        try await runtime.prepare(profileHome: fixture.home)
        try await runtime.select(profileHome: fixture.home, expectedAccountID: "workspace-A")
        try await runtime.release()
        #expect(try fixture.methods() == ["status", "prepare", "select", "complete"])
    }

    @Test func failedCancellationRetainsTheLeaseAndReconnectAllowsAnotherHandoff() async throws {
        let fixture = try RuntimeControlFixture()
        defer { fixture.clean() }
        let runtime = LiveRuntimeConnection(activeHome: fixture.home, controlHelper: fixture.helper)
        try await runtime.prepare(profileHome: fixture.home)
        try Data().write(to: fixture.home.appending(path: "unknown"))
        await #expect(throws: RuntimeSwitchError.indeterminate) {
            try await runtime.select(profileHome: fixture.home, expectedAccountID: "workspace-A")
        }
        await #expect(throws: RuntimeSwitchError.indeterminate) {
            try await runtime.prepare(profileHome: fixture.home)
        }
        #expect(try fixture.methods() == ["prepare", "select", "cancel"])
        try FileManager.default.removeItem(at: fixture.home.appending(path: "unknown"))
        try Data().write(to: fixture.home.appending(path: "reconnected"))
        let status = try await runtime.command("status")
        guard case let .array(rows) = status else { Issue.record("Expected runtime status"); return }
        #expect(rows.first?.objectValue?["runtimeID"]?.stringValue == "new-runtime")
        #expect(rows.first?.objectValue?["identityKnown"]?.boolValue == true)
        try await runtime.prepare(profileHome: fixture.home)
        try await runtime.select(profileHome: fixture.home, expectedAccountID: "workspace-A")
        try await runtime.release()
        #expect(try fixture.methods().suffix(5) == ["status", "cancel", "prepare", "select", "complete"])
    }
}

private struct RuntimeControlFixture {
    let home: URL
    let helper: URL
    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "runtime-control-\(UUID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        helper = home.appending(path: "control.py")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.copyItem(at: root.appending(path: "scripts/fixtures/bridge-v2-status.json"), to: home.appending(path: "status.json"))
        try """
        import json, pathlib, sys, time
        root = pathlib.Path(__file__).parent
        request = json.load(sys.stdin)
        method, params = request['method'], request['params']
        with (root / 'requests.jsonl').open('a') as log:
            log.write(json.dumps(request) + '\\n')
        state = root / 'lease.json'
        runtime = 'new-runtime' if (root / 'reconnected').exists() else 'runtime-1'
        if method in ('select', 'complete', 'cancel'):
            assert params['lease'] == json.loads(state.read_text()), 'Nested lease changed in transport'
        if (root / 'unknown').exists() and method in ('select', 'cancel'):
            print(json.dumps({'error': {'code': 'indeterminate', 'message': 'Fixture account is unknown'}}))
        else:
            if method == 'prepare':
                assert params['profileHome'] == str(root)
                result = {'transactionID': params['transactionID'], 'participants': [{'runtimeID': runtime,
                    'nativePID': 2147483647, 'socketPath': str(root / 'native.sock')}],
                    'deadlineUnixMs': int((time.time() + 120) * 1000)}
                state.write_text(json.dumps(result))
            elif method == 'status':
                row = json.loads((root / 'status.json').read_text())
                row['runtimeID'] = runtime
                result = [row]
            elif method == 'cancel' and (root / 'reconnected').exists():
                assert params['lease']['participants'][0]['runtimeID'] == 'runtime-1'
                result = []
            else:
                result = [{'runtimeID': runtime, 'accountID': 'workspace-A'}]
            if method in ('complete', 'cancel'):
                assert params['activeHome'] == str(root)
            print(json.dumps({'result': result}))
        """.write(to: helper, atomically: true, encoding: .utf8)
    }
    func methods() throws -> [String] {
        try String(contentsOf: home.appending(path: "requests.jsonl"), encoding: .utf8)
            .split(separator: "\n").map { line in
                let value = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
                return try #require(value.objectValue?["method"]?.stringValue)
            }
    }
    func clean() { try? FileManager.default.removeItem(at: home) }
}
