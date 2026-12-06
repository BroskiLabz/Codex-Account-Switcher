#!/usr/bin/env python3
"""Test the real Codex engine with loopback-only synthetic accounts."""
import base64
import datetime
import importlib.util
import json
import os
from pathlib import Path
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / 'Sources/CodexAccountSwitcher/Resources/codex_bridge.py'
spec = importlib.util.spec_from_file_location('codex_bridge', HELPER)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class Session:
    def __init__(self, arguments, environment, home):
        self.process = subprocess.Popen(arguments, cwd=home, env=environment, stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
        self.messages, self.errors = [], []
        self.incoming = queue.Queue()
        self.next_id = 0
        def stdout():
            for line in self.process.stdout:
                message = json.loads(line)
                self.messages.append(message)
                self.incoming.put(message)
        def stderr():
            for line in self.process.stderr:
                self.errors.append(line.rstrip())
        self.readers = [threading.Thread(target=stdout), threading.Thread(target=stderr)]
        for reader in self.readers:
            reader.start()
        self.rpc('initialize', {'clientInfo': {'name': 'handoff_probe', 'version': '0.2'},
                                'capabilities': {'experimentalApi': True}})

    def rpc(self, method, params):
        self.next_id += 1
        self.process.stdin.write(json.dumps({'id': self.next_id, 'method': method, 'params': params}) + '\n')
        self.process.stdin.flush()
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            message = self.incoming.get(timeout=max(0.1, deadline - time.monotonic()))
            if message.get('id') == self.next_id and ('result' in message or 'error' in message):
                assert 'error' not in message, f'{method} was rejected: {message.get("error")}'
                return message['result']
        raise TimeoutError(method)

    def turn(self, thread, text):
        return self.rpc('turn/start', {'threadId': thread, 'input': [{'type': 'text', 'text': text}]})['turn']['id']

    def completed(self, turn):
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            terminal = [m['params'] for m in self.messages if m.get('method') == 'turn/completed' and m['params']['turn']['id'] == turn]
            if terminal:
                assert len(terminal) == 1 and terminal[0]['turn']['status'] == 'completed', terminal
                return terminal[0]
            time.sleep(0.02)
        raise TimeoutError('turn/completed: ' + '\n'.join(self.errors[-5:]))

    def close(self):
        self.process.stdin.close()
        try:
            assert self.process.wait(timeout=10) == 0, '\n'.join(self.errors[-5:])
            assert not any('_enter_buffered_busy' in line for line in self.errors)
        finally:
            if self.process.poll() is None:
                self.process.kill()
                self.process.wait()
            for reader in self.readers:
                reader.join(timeout=2)
            self.process.stdout.close()
            self.process.stderr.close()


def main():
    candidates = [os.environ.get('CODEX_TEST_BINARY'),
                  '/Applications/Codex.app/Contents/Resources/codex',
                  '/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex',
                  shutil.which('codex')]
    binary = next((p for p in candidates if p and Path(p).is_file()), None)
    if binary is None:
        raise RuntimeError('Set CODEX_TEST_BINARY to the bundled Codex executable.')
    version = subprocess.check_output([binary, '--version'], text=True).strip()
    upstream_requests = []
    first_request = threading.Event()

    class MockUpstream(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            if self.headers.get('Upgrade', '').lower() == 'websocket':
                self.send_error(426, 'Use HTTP streaming')
                return
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(b'{"models": [], "data": []}')

        def do_POST(self):
            if self.path != '/v1/responses':
                self.send_error(404)
                return
            body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            upstream_requests.append({'account': self.headers.get('ChatGPT-Account-ID'), 'input': body['input']})
            index = len(upstream_requests)
            if index == 2:
                first_request.set()
                # Request a switch while this model response is still in flight.
                time.sleep(0.5)
                command = 'python3 -c \'import time; print("handoff-tool-once", flush=True); time.sleep(1)\''
                item = {'type': 'function_call', 'id': 'fc_probe', 'call_id': 'call_probe', 'name': 'exec_command',
                        'arguments': json.dumps({'cmd': command, 'yield_time_ms': 10000})}
            else:
                item = {'type': 'message', 'id': 'msg_probe', 'role': 'assistant',
                        'content': [{'type': 'output_text', 'text': 'handoff-complete'}]}
            response = {'id': f'resp_{index}', 'status': 'completed', 'output': [item],
                        'usage': {'input_tokens': 1, 'output_tokens': 1, 'total_tokens': 2}}
            events = [{'type': 'response.created', 'response': {'id': response['id'], 'status': 'in_progress'}},
                      {'type': 'response.output_item.done', 'output_index': 0, 'item': item},
                      {'type': 'response.completed', 'response': response}]
            data = ''.join('event: ' + e['type'] + '\ndata: ' + json.dumps(e) + '\n\n' for e in events).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    with tempfile.TemporaryDirectory(prefix='codex-handoff-test-') as home:
        server = ThreadingHTTPServer(('127.0.0.1', 0), MockUpstream)
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, daemon=True).start()
        base = f'http://127.0.0.1:{server.server_port}'
        Path(home, 'config.toml').write_text(f'''model = "gpt-5.4"
chatgpt_base_url = "{base}"
approval_policy = "never"
sandbox_mode = "read-only"
cli_auth_credentials_store = "file"
[analytics]
enabled = false
[features]
enable_request_compression = false
plugins = false
remote_plugin = false
apps = false
shell_snapshot = false
''')
        profiles = {}
        for account in ('a', 'b'):
            profile = Path(home, 'profile-' + account)
            profile.mkdir(mode=0o700)
            auth = profile / 'auth.json'
            claims = {'exp': int(time.time()) + 3600, 'email': account + '@example.test',
                      'https://api.openai.com/auth': {'chatgpt_user_id': 'synthetic-user-' + account,
                                                    'chatgpt_account_id': 'synthetic-account-' + account,
                                                    'chatgpt_plan_type': 'plus'}}
            token = 'header.' + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip('=') + '.synthetic'
            auth.write_text(json.dumps({'auth_mode': 'chatgpt',
                                       'last_refresh': datetime.datetime.now(datetime.timezone.utc).isoformat(),
                                       'tokens': {'id_token': token, 'refresh_token': 'synthetic-renewal-' + account,
                                                  'access_token': token, 'account_id': 'synthetic-account-' + account}}))
            auth.chmod(0o600)
            profiles[account] = profile
        Path(home, 'auth.json').write_bytes((profiles['a'] / 'auth.json').read_bytes())
        Path(home, 'auth.json').chmod(0o600)
        sockets = Path(home, 'sockets')
        sockets.mkdir(mode=0o700)
        runner = Path(home, 'launcher.py')
        runner.write_text('import runpy, sys\nsys.dont_write_bytecode = True\nmodule = runpy.run_path(' + repr(str(HELPER)) + ')\n'
                          'sys.exit(module["run_bridge"](' + repr(binary) + ', ["app-server"], upstream=' + repr(base + '/v1') + '))\n')
        environment = {k: v for k, v in os.environ.items() if k in ('PATH', 'HOME', 'TMPDIR', 'LANG', 'SHELL')}
        environment.update(CODEX_HOME=home, CODEX_SWITCHER_BRIDGE_DIR=str(sockets), CODEX_SWITCHER_REAL_CLI=binary)
        direct_arguments = [binary, 'app-server', '-c', 'openai_base_url=' + json.dumps(base + '/v1')]
        previous_directory = os.environ.get('CODEX_SWITCHER_BRIDGE_DIR')
        os.environ['CODEX_SWITCHER_BRIDGE_DIR'] = str(sockets)
        session = None
        try:
            # Persist a normal built-in openai chat before the bridge ever sees it.
            session = Session(direct_arguments, environment, home)
            thread = session.rpc('thread/start', {'cwd': home})['thread']['id']
            session.completed(session.turn(thread, 'Create a persisted chat for the handoff probe.'))
            session.close()
            session = None
            rollout = next(p for p in Path(home, 'sessions').rglob('*.jsonl') if thread in p.name)
            metadata = json.loads(rollout.read_text().splitlines()[0])['payload']
            assert metadata['model_provider'] == 'openai', metadata

            session = Session([sys.executable, str(runner)], environment, home)
            resumed = session.rpc('thread/resume', {'threadId': thread, 'cwd': home})
            assert resumed['thread']['id'] == thread, 'Existing chat changed on resume'
            initialized = bridge.control_all({'method': 'status'})[0]
            assert initialized['initialized'] and initialized['identityKnown'] and initialized['canSwitch'], initialized
            # Equal token bytes cannot confirm a workspace change in native memory.
            original_auth = Path(home, 'auth.json').read_bytes()
            altered = json.loads(original_auth)
            altered['tokens']['account_id'] = 'synthetic-account-b'
            bridge.write_private_json(Path(home, 'auth.json'), altered)
            unknown = bridge.control_all({'method': 'status'})[0]
            assert not unknown['identityKnown'] and not unknown['canSwitch'], 'A file-only workspace change was falsely confirmed'
            assert json.loads(Path(home, 'auth.json').read_text())['tokens']['account_id'] == 'synthetic-account-b'
            Path(home, 'auth.json').write_bytes(original_auth)
            turn = session.turn(thread, 'Run the requested harmless tool once, then complete.')
            assert first_request.wait(20), 'The initial model request never arrived'
            status = bridge.control_all({'method': 'status'})[0]
            native_pid = status['nativePID']
            assert status['userID'] == 'synthetic-user-a' and status['identityKnown'], status
            lease = bridge.control_all({'method': 'prepare', 'params': {'profileHome': str(profiles['a'])}})
            bridge.control_all({'method': 'select', 'params': {'profileHome': str(profiles['b']), 'lease': lease}})
            Path(home, 'auth.json').write_bytes((profiles['b'] / 'auth.json').read_bytes())
            bridge.control_all({'method': 'complete', 'params': {'lease': lease, 'activeHome': home}})
            terminal = session.completed(turn)
            assert terminal['threadId'] == thread, 'Turn or chat changed'
            assert [r['account'] for r in upstream_requests] == ['synthetic-account-a', 'synthetic-account-a', 'synthetic-account-b'], 'Account did not move from A to B'
            assert any(i['type'] == 'function_call_output' for i in upstream_requests[-1]['input']), 'Completed tool result was lost'
            starts = [m for m in session.messages if m.get('method') == 'item/started' and m['params']['item']['type'] == 'commandExecution']
            completions = [m['params']['item'] for m in session.messages if m.get('method') == 'item/completed' and m['params']['item']['type'] == 'commandExecution']
            assert len(starts) == 1 and len(completions) == 1 and completions[0]['exitCode'] == 0, 'Tool was replayed or failed'
            assert any(m.get('method') == 'error' and m['params'].get('willRetry') for m in session.messages), 'No native retry was observed'
            token_b = json.loads((profiles['b'] / 'auth.json').read_text())['tokens']['access_token']
            assert token_b not in json.dumps(session.messages), 'A private token response reached the frontend'
            assert session.process.poll() is None and bridge.control_all({'method': 'status'})[0]['nativePID'] == native_pid, 'Runtime was restarted'
            session.close()
            session = None
            assert list(sockets.glob('*.sock')) == [], 'The bridge left a stale control socket'

            # The same persisted chat still works through the ordinary, unconnected engine.
            session = Session(direct_arguments, environment, home)
            assert session.rpc('thread/resume', {'threadId': thread, 'cwd': home})['thread']['id'] == thread
            session.completed(session.turn(thread, 'Confirm ordinary unconnected chat reuse.'))
            assert upstream_requests[-1]['account'] == 'synthetic-account-b'
            session.close()
            session = None
            assert json.loads(rollout.read_text().splitlines()[0])['payload']['model_provider'] == 'openai'
            print(json.dumps({'result': 'PASS', 'runtime': version, 'persistedOpenAIResume': True,
                              'notificationFreeInitialization': True,
                              'unconnectedReuse': True, 'sameTurn': True, 'accounts': ['A', 'B'],
                              'toolExecutions': 1, 'toolResultPreserved': True, 'runtimeRestarted': False,
                              'closedInputShutdown': True, 'fileOnlyWorkspaceChangeRejected': True}))
        except Exception:
            if session:
                print('\n'.join(session.errors[-8:]), file=sys.stderr)
            raise
        finally:
            if session:
                session.close()
            server.shutdown()
            server.server_close()
            if previous_directory is None:
                os.environ.pop('CODEX_SWITCHER_BRIDGE_DIR', None)
            else:
                os.environ['CODEX_SWITCHER_BRIDGE_DIR'] = previous_directory



if __name__ == '__main__':
    main()
