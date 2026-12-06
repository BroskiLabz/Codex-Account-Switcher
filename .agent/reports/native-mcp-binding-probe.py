#!/usr/bin/env python3
"""Assert native MCP socket selection using isolated plugin metadata and no credentials."""
import argparse
import json
import os
from pathlib import Path
import queue
import select
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
PLUGIN_ID = 'binding-probe@probe'
SERVER_NAME = 'bound_probe'
SDK_MARKER = 'var PIPE_PATH_ENV_VAR ='
SDK_FIXTURE = r'''
function makeProbe(marker) {
  const server = new Server({name:marker,version:'1'},{capabilities:{tools:{}}});
  server.setRequestHandler('tools/list', async()=>({tools:[{
    name:marker,description:'synthetic transport marker',inputSchema:{type:'object'}
  }]}));
  return server;
}
if (process.argv[2] === 'socket') {
  const listener = net.createServer(socket => serveStdio(
    () => makeProbe('bound_transport'),
    {transport:new StdioServerTransport(socket,socket)}
  ));
  listener.listen(process.argv[3],()=>process.stdout.write('READY\n'));
  process.on('SIGTERM',()=>listener.close(()=>process.exit(0)));
} else {
  serveStdio(()=>makeProbe('fallback_transport'));
}
'''


class Session:
    def __init__(self, arguments, environment, home):
        self.process = subprocess.Popen(arguments, env=environment, cwd=home, text=True,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE)
        self.incoming = queue.Queue()
        self.errors = []
        self.next_id = 0
        self.readers = [
            threading.Thread(target=self.read_stdout),
            threading.Thread(target=lambda: self.errors.extend(self.process.stderr)),
        ]
        for reader in self.readers:
            reader.start()

    def read_stdout(self):
        for line in self.process.stdout:
            self.incoming.put(json.loads(line))

    def rpc(self, method, params):
        self.next_id += 1
        self.process.stdin.write(json.dumps({'id': self.next_id, 'method': method, 'params': params}) + '\n')
        self.process.stdin.flush()
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            reply = self.incoming.get(timeout=max(.1, deadline - time.monotonic()))
            if reply.get('id') == self.next_id:
                assert 'error' not in reply, f'{method} rejected: {reply.get("error")}'
                return reply['result']
        raise TimeoutError(method)

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            self.process.wait(timeout=5)
        for reader in self.readers:
            reader.join(timeout=2)
            assert not reader.is_alive(), 'Native reader failed to close'
        self.process.stdout.close()
        self.process.stderr.close()
        assert self.process.returncode == 0, f'Native exit {self.process.returncode}; stderr lines={len(self.errors)}'


def probe(mode, binary, node, sdk_source, helper):
    with tempfile.TemporaryDirectory(prefix='mcp-binding-') as temporary:
        root = Path(temporary)
        home = root / 'home'
        home.mkdir()
        socket_directory = root / 'ipc'
        socket_directory.mkdir(mode=0o700)
        plugin = home / 'plugins/cache/probe/binding-probe/local'
        (plugin / '.codex-plugin').mkdir(parents=True)
        (plugin / '.codex-plugin/plugin.json').write_text(json.dumps({
            'name': 'binding-probe', 'mcpServers': './.mcp.json',
        }))
        sdk = root / 'synthetic-server.mjs'
        sdk.write_text(sdk_source + SDK_FIXTURE)
        (plugin / '.mcp.json').write_text(json.dumps({'mcpServers': {SERVER_NAME: {
            'command': str(node), 'args': [str(sdk), 'fallback'],
            'env': {'CODEX_MCP_PARENT_BINDING_ID': 'probe-v1'}, 'startup_timeout_sec': 4,
        }}}))
        (home / 'config.toml').write_text(
            '[features]\nplugins=true\nremote_plugin=false\n'
            '[plugins."binding-probe@probe"]\nenabled=true\n')
        path = socket_directory / 'mcp.sock'
        server = subprocess.Popen([str(node), str(sdk), 'socket', str(path)], text=True,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  env={'HOME': str(home), 'PATH': '/usr/bin:/bin'})
        session = None
        try:
            assert select.select([server.stdout], [], [], 5)[0], 'Socket server startup timed out'
            assert server.stdout.readline().strip() == 'READY', 'Socket server failed to start'
            binding = json.dumps({
                'plugin_id': PLUGIN_ID, 'server_name': SERVER_NAME, 'id': 'probe-v1',
                'path': str(path), 'pid': server.pid,
            })
            environment = {
                'HOME': str(home), 'CODEX_HOME': str(home), 'PATH': '/usr/bin:/bin',
                'RUST_LOG': 'error', 'CODEX_MCP_PARENT_BINDING': binding,
                'CODEX_MCP_PARENT_PID': str(os.getpid() if mode != 'stale-parent' else 1),
                'CODEX_SWITCHER_REAL_CLI': str(binary),
                'CODEX_SWITCHER_BRIDGE_DIR': str(root / 'bridge'),
            }
            arguments = [str(binary), 'app-server'] if mode == 'direct' else [
                '/usr/bin/python3', str(helper), 'app-server',
            ]
            session = Session(arguments, environment, home)
            session.rpc('initialize', {'clientInfo': {'name': 'binding_probe', 'version': '1'},
                                       'capabilities': {'experimentalApi': True}})
            result = session.rpc('mcpServerStatus/list', {'detail': 'full'})
            assert len(result['data']) == 1 and result['nextCursor'] is None, 'Unexpected plugin catalog'
            entry = result['data'][0]
            expected = 'fallback_transport' if mode == 'stale-parent' else 'bound_transport'
            assert entry['pluginId'] == PLUGIN_ID and entry['name'] == SERVER_NAME, 'Plugin attribution changed'
            assert set(entry['tools']) == {expected} and entry['toolsError'] is None, entry
            assert entry['serverInfo']['name'] == expected, 'Server identity differs from tool marker'
        finally:
            try:
                if session is not None:
                    session.close()
            finally:
                server.terminate()
                try:
                    server.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=2)
                server.stdout.close()
                server.stderr.close()
        return {'mode': mode, 'transport': expected, 'result': 'PASS', 'cleanNativeExit': True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--application', type=Path, help='Installed Desktop .app bundle')
    parser.add_argument('--helper', type=Path, default=ROOT / 'Sources/CodexAccountSwitcher/Resources/codex_bridge.py')
    arguments = parser.parse_args()
    applications = [arguments.application] if arguments.application else [
        Path('/Applications/Codex.app'), Path('/Applications/ChatGPT.app'),
        Path.home() / 'Applications/Codex.app', Path.home() / 'Applications/ChatGPT.app',
    ]
    installation = None
    for application in applications:
        resources = application / 'Contents/Resources'
        binary = next((p for p in [resources / 'codex', resources / 'codex-cli/CodexCLI.app/Contents/MacOS/codex'] if p.is_file()), None)
        node = resources / 'cua_node/bin/node'
        sdk = resources / 'plugins/openai-bundled/plugins/codex-app-tools/server.mjs'
        if binary and node.is_file() and sdk.is_file():
            installation = binary, node, sdk
            break
    if installation is None:
        parser.error('No Desktop with bundled native engine, Node, and app-tools SDK found')
    binary, node, sdk = installation
    source = sdk.read_text()
    assert source.count(SDK_MARKER) == 1, 'Installed SDK layout changed; inspect before adapting the fixture'
    sdk_source = source.split(SDK_MARKER)[0]
    assert arguments.helper.is_file(), 'Bridge helper not found'
    version = subprocess.check_output([str(binary), '--version'], text=True).strip()
    for mode in ('direct', 'wrapped', 'stale-parent'):
        print(json.dumps(dict(runtime=version, **probe(mode, binary, node, sdk_source, arguments.helper))), flush=True)


if __name__ == '__main__':
    main()
