#!/usr/bin/env python3
"""Desktop's stdio launcher and a private, request-boundary account handoff.

Normal tools and approvals stay in the official Codex process. This helper never
replays a tool, restarts that process, or puts credentials in logs or arguments.
"""
import concurrent.futures
import base64
import http.client
import json
import os
from pathlib import Path
import queue
import re
import secrets
import signal
import socket
import socketserver
import stat
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
import urllib.error

RETRY_SECONDS = 3
VERIFIED_RUNTIMES = {'0.174.0-alpha.17'}
HOP_HEADERS = {'host', 'connection', 'transfer-encoding', 'content-length', 'keep-alive', 'upgrade', 'proxy-authorization', 'proxy-authenticate', 'te', 'trailer'}


def bridge_directory():
    path = Path(os.environ.get('CODEX_SWITCHER_BRIDGE_DIR', f'/tmp/codex-switcher-{os.getuid()}'))
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise RuntimeError('The bridge directory must be private to the current user.')
    return path


def credential(home):
    path = Path(home) / 'auth.json'
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise RuntimeError('Account credentials must be a private file owned by the current user.')
    value = json.loads(path.read_text())
    tokens = value.get('tokens') or {}
    if not isinstance(tokens.get('access_token'), str) or not tokens['access_token'] or not tokens.get('account_id'):
        raise RuntimeError('This profile has no ChatGPT access token and account ID.')
    return tokens


def same_identity(expected, actual_token):
    if secrets.compare_digest(expected['access_token'], actual_token):
        return True
    def claims(token):
        try:
            payload = token.split('.')[1]
            return json.loads(base64.urlsafe_b64decode(payload + '=' * (-len(payload) % 4)))
        except (ValueError, IndexError):
            return {}
    expected_claims = claims(expected['access_token'])
    actual_claims = claims(actual_token)
    expected_auth = expected_claims.get('https://api.openai.com/auth') or {}
    actual_auth = actual_claims.get('https://api.openai.com/auth') or {}
    expected_user = expected_auth.get('chatgpt_user_id') or expected_auth.get('user_id') or expected_claims.get('sub')
    actual_user = actual_auth.get('chatgpt_user_id') or actual_auth.get('user_id') or actual_claims.get('sub')
    return bool(expected_user and expected_user == actual_user and actual_auth.get('chatgpt_account_id') == expected['account_id'])


class Bridge:
    def __init__(self, process=None):
        self.process = process
        self.condition = threading.Condition()
        self.write_lock = threading.Lock()
        self.pending = {}
        self.private_prefix = 'switcher-' + secrets.token_hex(16) + '-'
        self.pending_starts = {}
        self.turns = set()
        self.held = set()
        self.retry_deadlines = {}
        self.unacknowledged = {}
        self.forwarding = 0
        self.queued = []
        self.gated = False
        self.initialized = False
        self.initialization_id = None
        self.runtime_version = None
        self.selected_home = None
        self.latest_limits = None
        self.closed = False
        self.gate_generation = 0

    def send(self, message):
        with self.write_lock:
            self.process.stdin.write(json.dumps(message, separators=(',', ':')).encode() + b'\n')
            self.process.stdin.flush()

    def rpc(self, method, params, timeout=15):
        request_id = self.private_prefix + secrets.token_hex(16)
        reply = queue.Queue(maxsize=1)
        with self.condition:
            self.pending[request_id] = reply
        try:
            self.send({'id': request_id, 'method': method, 'params': params})
            message = reply.get(timeout=timeout)
            if 'error' in message:
                raise RuntimeError('Codex rejected the account operation.')
            return message.get('result', {})
        except queue.Empty:
            raise RuntimeError('Codex did not acknowledge the account operation in time.') from None
        finally:
            with self.condition:
                self.pending.pop(request_id, None)

    def from_desktop(self, message):
        if message.get('method') == 'initialize':
            self.initialization_id = message.get('id')
            message.setdefault('params', {}).setdefault('capabilities', {})['experimentalApi'] = True
        if message.get('method') == 'initialized':
            self.initialized = True
        if message.get('method') in ('thread/start', 'thread/resume', 'thread/fork'):
            params = message.setdefault('params', {})
            if params.get('modelProvider') in (None, 'openai', 'switcher-openai'):
                params['modelProvider'] = 'switcher-openai'
        with self.condition:
            if self.gated and message.get('method') == 'turn/start':
                self.queued.append(message)
                return
            if message.get('method') == 'turn/start':
                self.pending_starts[message.get('id')] = (message.get('params') or {}).get('threadId')
        self.send(message)

    def from_codex(self, message):
        with self.condition:
            if self.initialization_id is not None and message.get('id') == self.initialization_id and 'result' in message:
                agent = (message.get('result') or {}).get('userAgent', '')
                match = re.search(r'/([^ ]+)', agent)
                self.runtime_version = match.group(1) if match else None
            reply = self.pending.get(message.get('id'))
            if reply is not None and ('result' in message or 'error' in message):
                reply.put(message)
                return False
            if isinstance(message.get('id'), str) and message['id'].startswith(self.private_prefix):
                # Timed-out and duplicate private replies can contain tokens too.
                return False
            request_id = message.get('id')
            if request_id in self.pending_starts and ('result' in message or 'error' in message):
                starting = self.pending_starts.pop(request_id)
                if starting and 'result' in message:
                    self.turns.add(starting)
            params = message.get('params') or {}
            method = message.get('method')
            thread = params.get('threadId')
            if method == 'turn/started' and thread:
                self.turns.add(thread)
            elif method == 'turn/completed':
                self.turns.discard(thread)
                self.held.discard(thread)
            elif method == 'error' and params.get('willRetry') and thread in self.retry_deadlines:
                details = (params.get('error') or {}).get('additionalDetails') or ''
                if f'Waiting for account handoff ({self.gate_generation})' in details and self.unacknowledged.get(thread, 0):
                    self.unacknowledged[thread] -= 1
                    if self.unacknowledged[thread] == 0:
                        self.held.add(thread)
            elif method == 'account/rateLimits/updated':
                self.latest_limits = params
            self.condition.notify_all()
        if method == 'account/chatgptAuthTokens/refresh' and self.selected_home:
            threading.Thread(target=self.refresh, args=(message,), daemon=True).start()
            return False
        return True

    def admission(self, thread):
        with self.condition:
            if not self.gated:
                return True
            # A retry has begun again; wait for its next native retry acknowledgement.
            self.held.discard(thread)
            if thread:
                deadline = time.monotonic() + RETRY_SECONDS
                if self.unacknowledged.get(thread, 0):
                    deadline = min(deadline, self.retry_deadlines[thread])
                self.retry_deadlines[thread] = deadline
                self.unacknowledged[thread] = self.unacknowledged.get(thread, 0) + 1
            self.condition.notify_all()
            return False

    def wait_boundary(self, timeout=45):
        deadline = time.monotonic() + timeout
        with self.condition:
            while True:
                ready = not self.pending_starts and not self.forwarding and self.turns <= self.held
                # shortcut: relies on verified Retry-After timing; use an engine pause API before widening runtime support.
                window = all(self.retry_deadlines.get(t, 0) - time.monotonic() > 1 for t in self.turns)
                if ready and window:
                    return
                if self.closed:
                    raise RuntimeError('The connected Codex process exited.')
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise RuntimeError('Still waiting for running model requests to finish. No account was changed.')
                self.condition.wait(min(remaining, 0.1))

    def release(self):
        with self.condition:
            self.gate_generation += 1
            self.gated = False
            self.held.clear()
            self.retry_deadlines.clear()
            self.unacknowledged.clear()
            queued, self.queued = self.queued, []
            self.condition.notify_all()
        for message in queued:
            self.from_desktop(message)

    def expire_gate(self, generation):
        with self.condition:
            if generation != self.gate_generation:
                return
            self.release()

    def control(self, request):
        method = request.get('method')
        params = request.get('params') or {}
        if method == 'status':
            return {'initialized': self.initialized, 'pid': self.process.pid, 'gated': self.gated, 'runningTurns': len(self.turns),
                    'runtimeVersion': self.runtime_version, 'canSwitch': self.runtime_version in VERIFIED_RUNTIMES, 'rateLimits': self.latest_limits}
        if not self.initialized:
            raise RuntimeError('Codex has not completed initialization.')
        if method == 'prepare':
            if self.runtime_version not in VERIFIED_RUNTIMES:
                raise RuntimeError('Live handoff has not been verified for this Codex runtime version.')
            with self.condition:
                if self.gated:
                    raise RuntimeError('Another account switch is already in progress.')
                self.gated = True
                self.gate_generation += 1
                generation = self.gate_generation
            watchdog = threading.Timer(90, self.expire_gate, args=(generation,))
            watchdog.daemon = True
            watchdog.start()
            try:
                self.wait_boundary()
                if params.get('profileHome'):
                    expected = credential(params['profileHome'])
                    actual = self.rpc('getAuthStatus', {'includeToken': True, 'refreshToken': False})
                    if not same_identity(expected, actual.get('authToken') or ''):
                        raise RuntimeError('The connected runtime has a different or newer sign-in. Refresh accounts and retry.')
            except Exception:
                self.release()
                raise
            return {}
        if method == 'select':
            if not self.gated:
                raise RuntimeError('The request barrier is not active.')
            home = params['profileHome']
            tokens = credential(home)
            self.wait_boundary()
            self.rpc('account/login/start', {'type': 'chatgptAuthTokens', 'accessToken': tokens['access_token'], 'chatgptAccountId': tokens['account_id']})
            actual = self.rpc('getAuthStatus', {'includeToken': True, 'refreshToken': False})
            if not secrets.compare_digest(actual.get('authToken') or '', tokens['access_token']):
                raise RuntimeError('The running Codex process did not confirm the selected account.')
            self.selected_home = home
            return {'accountID': tokens['account_id']}
        if method == 'release':
            self.release()
            return {}
        raise RuntimeError('Unknown bridge operation.')

    def refresh(self, message):
        try:
            profile_home = self.selected_home
            active_file = Path(os.environ.get('CODEX_HOME', str(Path.home() / '.codex'))) / 'auth.json'
            try:
                active_before = active_file.read_bytes()
            except OSError:
                active_before = None
            real = os.environ['CODEX_SWITCHER_REAL_CLI']
            environment = dict(os.environ, CODEX_HOME=profile_home, CODEX_CLI_PATH=real)
            # The isolated CLI owns refresh-token rotation, using its native locking.
            requests = [
                {'id': 1, 'method': 'initialize', 'params': {'clientInfo': {'name': 'switcher_refresh', 'version': '0.1'}}},
                {'method': 'initialized'},
                {'id': 2, 'method': 'account/read', 'params': {'refreshToken': True}},
            ]
            with subprocess.Popen([real, 'app-server', '-c', 'cli_auth_credentials_store="file"', '-c', 'features.apps=false', '-c', 'features.plugins=false'], env=environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as child:
                for request in requests:
                    child.stdin.write(json.dumps(request).encode() + b'\n')
                child.stdin.flush()
                timer = threading.Timer(7, child.terminate)
                timer.start()
                try:
                    for line in child.stdout:
                        response = json.loads(line)
                        if response.get('id') == 2:
                            if 'error' in response:
                                raise RuntimeError('Account sign-in needs renewal.')
                            break
                    else:
                        raise RuntimeError('Account renewal timed out.')
                finally:
                    timer.cancel()
                    child.terminate()
                    try:
                        child.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        child.kill()
                        child.wait()
            if self.selected_home != profile_home:
                raise RuntimeError('The account changed during renewal.')
            tokens = credential(profile_home)
            if active_before is not None:
                active_tokens = json.loads(active_before).get('tokens') or {}
                if active_tokens.get('account_id') == tokens['account_id'] and active_file.read_bytes() == active_before:
                    import tempfile
                    descriptor, temporary = tempfile.mkstemp(prefix='.switcher-refresh-', dir=active_file.parent)
                    try:
                        with os.fdopen(descriptor, 'wb') as output:
                            output.write((Path(profile_home) / 'auth.json').read_bytes())
                            output.flush()
                            os.fsync(output.fileno())
                        os.replace(temporary, active_file)
                    finally:
                        if os.path.exists(temporary):
                            os.unlink(temporary)
            self.send({'id': message['id'], 'result': {'accessToken': tokens['access_token'], 'chatgptAccountId': tokens['account_id']}})
        except Exception:
            self.send({'id': message['id'], 'error': {'code': -32000, 'message': 'Account sign-in could not be renewed. Sign in to this profile again.'}})


def proxy_handler(bridge, upstream):
    from http.server import BaseHTTPRequestHandler
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    class Proxy(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def log_message(self, *args):
            pass

        def do_GET(self):
            self.forward()

        def do_POST(self):
            self.forward()

        def forward(self):
            if self.headers.get('Origin') or not self.headers.get('Authorization'):
                self.send_error(403)
                return
            path = urllib.parse.urlsplit(self.path)
            if path.scheme or path.netloc or not path.path.startswith('/') or path.path.startswith('//') or any(
                part in ('.', '..') for part in urllib.parse.unquote(path.path).split('/')
            ):
                self.send_error(404)
                return
            if self.headers.get('Upgrade', '').lower() == 'websocket':
                self.send_error(426, 'Use HTTPS streaming')
                return
            try:
                length = int(self.headers.get('Content-Length', '0'))
            except ValueError:
                self.send_error(400)
                return
            # shortcut: native requests have Content-Length; add decoding before supporting chunked uploads.
            if length < 0 or length > 128 * 1024 * 1024 or self.headers.get('Transfer-Encoding'):
                self.send_error(413)
                return
            body = self.rfile.read(length) if length else None
            thread = self.headers.get('thread-id') or self.headers.get('session-id')
            if self.command == 'POST' and path.path in ('/responses', '/responses/compact') and not bridge.admission(thread):
                data = json.dumps({'error': {'type': 'server_error', 'message': f'Waiting for account handoff ({bridge.gate_generation})'}}).encode()
                self.send_response(503)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Retry-After', str(RETRY_SECONDS))
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            response = None
            with bridge.condition:
                bridge.forwarding += 1
            try:
                headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_HEADERS}
                request = urllib.request.Request(upstream.rstrip('/') + self.path, data=body, headers=headers, method=self.command)
                try:
                    response = urllib.request.build_opener(NoRedirect()).open(request, timeout=300)
                except urllib.error.HTTPError as error:
                    response = error
                if 300 <= response.status < 400:
                    self.send_error(502, 'The upstream endpoint redirected the request')
                    return
                self.send_response(response.status)
                for key, value in response.getheaders():
                    if key.lower() not in HOP_HEADERS:
                        self.send_header(key, value)
                self.send_header('Connection', 'close')
                self.end_headers()
                self.close_connection = True
                while True:
                    block = response.read1(65536)
                    if not block:
                        break
                    self.wfile.write(block)
                    self.wfile.flush()
            except (OSError, http.client.HTTPException):
                self.close_connection = True
            finally:
                if response is not None:
                    response.close()
                with bridge.condition:
                    bridge.forwarding -= 1
                    bridge.condition.notify_all()
    return Proxy


def control_all(request):
    paths = sorted(bridge_directory().glob('*.sock'))
    live = []
    for path in paths:
        if path.stem.isdigit():
            try:
                os.kill(int(path.stem), 0)
            except ProcessLookupError:
                path.unlink(missing_ok=True)
                continue
        live.append(path)
    paths = live
    if not paths:
        raise RuntimeError('No connected Codex runtime. Launch Codex through the switcher once.')
    def call(path):
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(55)
            client.connect(str(path))
            client.sendall(json.dumps(request).encode() + b'\n')
            with client.makefile('rb') as stream:
                result = json.loads(stream.readline(1024 * 1024))
            if 'error' in result:
                raise RuntimeError(result['error'])
            return result['result']
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(paths)) as executor:
        results = list(executor.map(call, paths))
    return results


def run_bridge(real, arguments, upstream='https://chatgpt.com/backend-api/codex'):
    from http.server import ThreadingHTTPServer
    bridge = Bridge()
    http = ThreadingHTTPServer(('127.0.0.1', 0), proxy_handler(bridge, upstream))
    http.daemon_threads = True
    threading.Thread(target=http.serve_forever, daemon=True).start()
    overrides = {
        'model_provider': 'switcher-openai',
        'model_providers.switcher-openai.name': 'OpenAI',
        'model_providers.switcher-openai.base_url': f'http://127.0.0.1:{http.server_port}',
        'model_providers.switcher-openai.wire_api': 'responses',
        'model_providers.switcher-openai.requires_openai_auth': True,
        'model_providers.switcher-openai.supports_websockets': False,
        'model_providers.switcher-openai.request_max_retries': 0,
        'model_providers.switcher-openai.stream_max_retries': 100,
    }
    child_args = list(arguments)
    for key, value in overrides.items():
        child_args += ['-c', key + '=' + json.dumps(value)]
    environment = dict(os.environ, CODEX_CLI_PATH=real)
    bridge.process = subprocess.Popen([real] + child_args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=None, env=environment)
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: bridge.process.terminate() if bridge.process.poll() is None else None)
    socket_path = bridge_directory() / (str(os.getpid()) + '.sock')

    class Control(socketserver.StreamRequestHandler):
        def handle(self):
            try:
                request = json.loads(self.rfile.readline(65536))
                response = {'result': bridge.control(request)}
            except Exception as error:
                # Protocol errors describe operations, never raw server/token responses.
                response = {'error': str(error) if isinstance(error, RuntimeError) else 'The bridge operation failed.'}
            self.wfile.write(json.dumps(response).encode() + b'\n')

    class Server(socketserver.ThreadingUnixStreamServer):
        daemon_threads = True
    control = Server(str(socket_path), Control)
    os.chmod(socket_path, 0o600)
    threading.Thread(target=control.serve_forever, daemon=True).start()

    def desktop_input():
        try:
            for line in sys.stdin.buffer:
                try:
                    message = json.loads(line)
                    if not isinstance(message, dict):
                        raise ValueError('Not a JSON-RPC object')
                except ValueError:
                    with bridge.write_lock:
                        bridge.process.stdin.write(line)
                        bridge.process.stdin.flush()
                    continue
                bridge.from_desktop(message)
        finally:
            bridge.process.stdin.close()
    threading.Thread(target=desktop_input, daemon=True).start()
    try:
        for line in bridge.process.stdout:
            try:
                message = json.loads(line)
                forward = bridge.from_codex(message) if isinstance(message, dict) else True
            except ValueError:
                forward = True
            if forward:
                sys.stdout.buffer.write(line)
                sys.stdout.buffer.flush()
        return bridge.process.wait()
    finally:
        with bridge.condition:
            bridge.closed = True
            bridge.condition.notify_all()
        control.shutdown()
        control.server_close()
        socket_path.unlink(missing_ok=True)
        http.shutdown()
        if bridge.process.poll() is None:
            bridge.process.terminate()
            bridge.process.wait(timeout=5)


def main():
    if sys.argv[1:2] == ['--control']:
        try:
            result = {'result': control_all(json.load(sys.stdin))}
        except Exception as error:
            result = {'error': str(error) if isinstance(error, RuntimeError) else 'The connected runtime is unavailable.'}
        print(json.dumps(result))
        return 0
    real = os.environ.get('CODEX_SWITCHER_REAL_CLI')
    if not real or not Path(real).is_file() or Path(real).resolve() == Path(__file__).resolve():
        print('The switcher needs the original Codex executable path.', file=sys.stderr)
        return 1
    if 'app-server' not in sys.argv[1:] or any(a in sys.argv for a in ('generate-ts', 'generate-json-schema', 'proxy', 'daemon', '--print-startup-config', '--help', '-h', '--version', '-V')):
        os.execve(real, [real] + sys.argv[1:], dict(os.environ, CODEX_CLI_PATH=real))
    return run_bridge(real, sys.argv[1:])


if __name__ == '__main__':
    sys.exit(main())
