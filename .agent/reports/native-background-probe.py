#!/usr/bin/env python3
"""Test the real Codex engine with loopback-only synthetic accounts."""
import importlib.util
import json
import base64
import re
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
ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / 'Sources/CodexAccountSwitcher/Resources/codex_bridge.py'
spec = importlib.util.spec_from_file_location('codex_bridge', HELPER)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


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
            if index == 1:
                first_request.set()
                # Request a switch while this model response is still in flight.
                time.sleep(0.5)
                command = 'python3 -c \'import time; print("handoff-tool-once", flush=True); time.sleep(30)\''
                item = {'type': 'function_call', 'id': 'fc_probe', 'call_id': 'call_probe', 'name': 'exec_command',
                        'arguments': json.dumps({'cmd': command, 'yield_time_ms': 1})}
            elif index == 2 or (index > 2 and 'Process running with session ID' in [i.get('output', '') for i in body['input'] if i.get('type') == 'function_call_output'][-1]):
                outputs = [i.get('output', '') for i in body['input'] if i.get('type') == 'function_call_output']
                match = re.search(r'(?:session ID|session_id)[^0-9]*(\d+)', str(outputs[-1]))
                assert match, str(outputs)
                item = {'type': 'function_call', 'id': f'fc_poll_{index}', 'call_id': f'call_poll_{index}', 'name': 'write_stdin',
                        'arguments': json.dumps({'session_id': int(match.group(1)), 'chars': '', 'yield_time_ms': 1000})}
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
        def synthetic(account):
            claims = {'https://api.openai.com/auth': {'chatgpt_user_id': 'synthetic-user-' + account, 'chatgpt_account_id': 'synthetic-account-' + account}}
            payload = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip('=')
            return 'header.' + payload + '.synthetic'

        for account in ('a', 'b'):
            profile = Path(home, 'profile-' + account)
            profile.mkdir(mode=0o700)
            auth = profile / 'auth.json'
            auth.write_text(json.dumps({'tokens': {'access_token': synthetic(account),
                                                  'account_id': 'synthetic-account-' + account}}))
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
        previous_directory = os.environ.get('CODEX_SWITCHER_BRIDGE_DIR')
        os.environ['CODEX_SWITCHER_BRIDGE_DIR'] = str(sockets)
        process = subprocess.Popen([sys.executable, str(runner)], cwd=home, env=environment,
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
        incoming = queue.Queue()
        messages, errors = [], []

        def read_stdout():
            for line in process.stdout:
                message = json.loads(line)
                messages.append(message)
                incoming.put(message)

        def read_stderr():
            for line in process.stderr:
                errors.append(line.rstrip())

        threading.Thread(target=read_stdout, daemon=True).start()
        threading.Thread(target=read_stderr, daemon=True).start()
        next_id = 0

        def rpc(method, params):
            nonlocal next_id
            next_id += 1
            process.stdin.write(json.dumps({'id': next_id, 'method': method, 'params': params}) + '\n')
            process.stdin.flush()
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                message = incoming.get(timeout=max(0.1, deadline - time.monotonic()))
                if message.get('id') == next_id and ('result' in message or 'error' in message):
                    assert 'error' not in message, f'{method} was rejected: {message.get("error")}'
                    return message['result']
            raise TimeoutError(method)

        try:
            process.stdin.write('\n')
            process.stdin.flush()
            rpc('initialize', {'clientInfo': {'name': 'handoff_probe', 'version': '0.1'},
                               'capabilities': {'experimentalApi': True}})
            process.stdin.write('{"method":"initialized"}\n')
            process.stdin.flush()
            rpc('account/login/start', {'type': 'chatgptAuthTokens', 'accessToken': synthetic('a'),
                                        'chatgptAccountId': 'synthetic-account-a', 'chatgptPlanType': 'plus'})
            thread = rpc('thread/start', {'cwd': home, 'ephemeral': True})['thread']['id']
            turn = rpc('turn/start', {'threadId': thread, 'input': [
                {'type': 'text', 'text': 'Run the requested harmless tool once, then complete.'}]})['turn']['id']
            assert first_request.wait(20), 'The initial model request never arrived'
            handoff_started = time.monotonic()
            native_pid = bridge.control_all({'method': 'status'})[0]['nativePID']
            lease = bridge.control_all({'method': 'prepare', 'params': {'profileHome': str(profiles['a'])}})
            bridge.control_all({'method': 'select', 'params': {'profileHome': str(profiles['b']), 'lease': lease}})
            print(json.dumps({'handoffSelectedSeconds': time.monotonic() - handoff_started, 'commandCompletedAtSelect': any(m.get('method') == 'item/completed' and m['params']['item']['type'] == 'commandExecution' for m in messages)}))
            Path(home, 'auth.json').write_bytes((profiles['b'] / 'auth.json').read_bytes())
            bridge.control_all({'method': 'complete', 'params': {'lease': lease, 'activeHome': home}})
            deadline = time.monotonic() + 60
            while time.monotonic() < deadline and not any(m.get('method') == 'turn/completed' for m in messages):
                time.sleep(0.02)
            terminal = [m['params'] for m in messages if m.get('method') == 'turn/completed']
            assert len(terminal) == 1 and terminal[0]['turn']['status'] == 'completed', 'The native turn failed or did not complete'
            assert terminal[0]['turn']['id'] == turn and terminal[0]['threadId'] == thread, 'Turn or chat changed'
            assert [r['account'] for r in upstream_requests] == ['synthetic-account-a'] + ['synthetic-account-b'] * (len(upstream_requests) - 1), str(upstream_requests)
            assert any(i['type'] == 'function_call_output' for i in upstream_requests[-1]['input']), 'Completed tool result was lost'
            starts = [m for m in messages if m.get('method') == 'item/started' and m['params']['item']['type'] == 'commandExecution']
            completions = [m['params']['item'] for m in messages if m.get('method') == 'item/completed' and m['params']['item']['type'] == 'commandExecution']
            print(json.dumps({'nativeCommandStarts': starts, 'nativeCommandCompletions': completions, 'modelInputs': [r['input'] for r in upstream_requests]}, default=str))
            assert any(m.get('method') == 'error' and m['params'].get('willRetry') for m in messages), 'No native retry was observed'
            assert synthetic('b') not in json.dumps(messages), 'A private token response reached the frontend'
            assert process.poll() is None and bridge.control_all({'method': 'status'})[0]['nativePID'] == native_pid, 'Runtime was restarted'
            print(json.dumps({'result': 'PASS', 'runtime': version, 'sameTurn': True, 'accounts': ['A', 'B'],
                              'toolExecutions': len(starts), 'toolResultPreserved': True, 'runtimeRestarted': False}))
        except Exception:
            print('\n'.join(errors[-8:]), file=sys.stderr)
            raise
        finally:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            server.shutdown()
            if previous_directory is None:
                os.environ.pop('CODEX_SWITCHER_BRIDGE_DIR', None)
            else:
                os.environ['CODEX_SWITCHER_BRIDGE_DIR'] = previous_directory


if __name__ == '__main__':
    main()
