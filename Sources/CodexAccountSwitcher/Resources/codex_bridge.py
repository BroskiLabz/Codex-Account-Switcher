#!/usr/bin/env python3
"""Desktop's stdio launcher and a private, request-boundary account handoff.

Normal tools and approvals stay in the official Codex process. This helper never
replays a tool, restarts that process, or puts credentials in logs or arguments.
"""
import concurrent.futures
import hashlib
import contextlib
import fcntl
import select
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

PROTOCOL_VERSION = 2
TRANSACTION_SECONDS = 120
CONTROL_SECONDS = 130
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


class BridgeError(RuntimeError):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


@contextlib.contextmanager
def private_lock(path, timeout=5):
    descriptor = os.open(str(path), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(descriptor)
        if info.st_uid != os.getuid() or info.st_mode & 0o077 or not stat.S_ISREG(info.st_mode):
            raise BridgeError('unavailable', 'The account lock must be private to the current user.')
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise BridgeError('unavailable', 'Another account writer did not release its lock in time.') from None
                time.sleep(0.05)
        yield
    finally:
        os.close(descriptor)


def token_identity(token):
    try:
        value = token.split('.')[1]
        claims = json.loads(base64.urlsafe_b64decode(value + '=' * (-len(value) % 4)))
        auth = claims.get('https://api.openai.com/auth') or {}
        return {'accountID': auth.get('chatgpt_account_id'),
                'userID': auth.get('chatgpt_user_id') or auth.get('user_id') or claims.get('sub')}
    except (ValueError, IndexError, AttributeError):
        return {'accountID': None, 'userID': None}


def ancestor_pids():
    result, current = [], os.getppid()
    for _ in range(16):
        if current <= 1 or current in result:
            break
        result.append(current)
        try:
            current = int(subprocess.check_output(['/bin/ps', '-o', 'ppid=', '-p', str(current)],
                                                  stderr=subprocess.DEVNULL, timeout=2).strip())
        except (ValueError, OSError, subprocess.SubprocessError):
            break
    return result


class Bridge:
    def __init__(self, process=None):
        self.process = process
        self.condition = threading.Condition()
        self.write_lock = threading.Lock()
        self.operation_lock = threading.Lock()
        self.mutation_requests = set()
        self.pending = {}
        self.private_prefix = 'switcher-' + secrets.token_hex(16) + '-'
        self.pending_starts = {}
        self.turns = set()
        self.held = set()
        self.retry_deadlines = {}
        self.unacknowledged = {}
        self.rejected_requests = {}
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
        self.runtime_id = secrets.token_hex(16)
        self.lease = None
        self.indeterminate = False
        self.mutating = False
        self.selection_dirty = False
        self.active_home = str(Path(os.environ.get('CODEX_HOME', str(Path.home() / '.codex'))))
        self.known_tokens = None
        self.workers = []

    def send(self, message):
        with self.write_lock:
            self.process.stdin.write(json.dumps(message, separators=(',', ':')).encode() + b'\n')
            self.process.stdin.flush()

    def rpc(self, method, params, timeout=15):
        if self.lease is not None:
            timeout = min(timeout, self.lease['deadlineUnixMs'] / 1000 - time.time())
            if timeout <= 0:
                raise BridgeError('indeterminate' if (self.mutating or self.selection_dirty) else 'expired', 'The account transaction expired.')
        request_id = self.private_prefix + secrets.token_hex(16)
        reply = queue.Queue(maxsize=1)
        with self.condition:
            self.pending[request_id] = reply
            if method == 'account/login/start':
                self.mutation_requests.add(request_id)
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
        with self.condition:
            if self.gated and message.get('method') == 'turn/start':
                self.queued.append(message)
                return
            if message.get('method') == 'turn/start':
                self.pending_starts[message.get('id')] = (message.get('params') or {}).get('threadId')
        self.send(message)

    def from_codex(self, message):
        with self.condition:
            if self.initialization_id is not None and message.get('id') == self.initialization_id and ('result' in message or 'error' in message):
                self.initialization_id = None
                result = message.get('result')
                agent = result.get('userAgent') if isinstance(result, dict) else None
                match = re.search(r'/([^ ]+)', agent) if isinstance(agent, str) else None
                if 'error' not in message and 'method' not in message and match:
                    # Desktop can send its next RPC without an initialized notification.
                    self.runtime_version = match.group(1)
                    self.initialized = True
            if 'result' in message or 'error' in message:
                self.mutation_requests.discard(message.get('id'))
                self.condition.notify_all()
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
                    requests = self.rejected_requests.get(thread, {})
                    if requests:
                        requests.pop(next(iter(requests)))
                    self.unacknowledged[thread] -= 1
                    if self.unacknowledged[thread] == 0:
                        self.held.add(thread)
            elif method == 'account/rateLimits/updated':
                self.latest_limits = params
            self.condition.notify_all()
        if method == 'account/chatgptAuthTokens/refresh':
            worker = threading.Thread(target=self.refresh, args=(message,))
            self.workers.append(worker)
            worker.start()
            return False
        return True

    def admission(self, thread, request_key=None):
        with self.condition:
            if not self.gated:
                return True
            # A retry has begun again; wait for its next native retry acknowledgement.
            self.held.discard(thread)
            if thread:
                deadline = time.monotonic() + RETRY_SECONDS
                requests = self.rejected_requests.setdefault(thread, {})
                requests[request_key or secrets.token_hex(8)] = deadline
                self.retry_deadlines[thread] = min(requests.values())
                self.unacknowledged[thread] = len(requests)
            self.condition.notify_all()
            return False

    def wait_boundary(self, timeout=45):
        deadline = time.monotonic() + timeout
        if self.lease is not None:
            deadline = min(deadline, time.monotonic() + self.lease['deadlineUnixMs'] / 1000 - time.time())
        with self.condition:
            while True:
                if self.lease is not None:
                    self.check_lease(self.lease)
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
            self.rejected_requests.clear()
            queued, self.queued = self.queued, []
            self.condition.notify_all()
        for message in queued:
            self.from_desktop(message)

    def expire_gate(self, generation):
        with self.condition:
            if generation != self.gate_generation:
                return
            if self.mutating or self.selection_dirty:
                self.indeterminate = True
                self.condition.notify_all()
            else:
                self.release()

    def check_lease(self, lease):
        expected = next((p for p in (lease or {}).get('participants', []) if p.get('runtimeID') == self.runtime_id), None)
        if expected is None or expected.get('nativePID') != self.process.pid:
            raise BridgeError('conflict', 'The native transaction participant changed.')
        if not self.gated or self.lease != lease:
            raise BridgeError('indeterminate' if (self.mutating or self.selection_dirty) else 'expired', 'The account transaction is no longer active.')
        if time.time() * 1000 >= lease['deadlineUnixMs'] or self.indeterminate:
            if self.mutating or self.selection_dirty:
                self.indeterminate = True
            raise BridgeError('indeterminate' if (self.mutating or self.selection_dirty) else 'expired', 'The account transaction expired.')

    def status(self):
        identity = {'accountID': None, 'userID': None}
        confirmed = False
        if self.initialized and not self.indeterminate and not self.mutating:
            try:
                expected = credential(self.active_home)
                actual = self.rpc('getAuthStatus', {'includeToken': True, 'refreshToken': False}, timeout=2)
                token = actual.get('authToken') or ''
                confirmed = same_identity(expected, token)
                if confirmed:
                    self.known_tokens = expected
                    identity = token_identity(token)
                    identity['accountID'] = expected['account_id']
            except (OSError, RuntimeError, ValueError):
                pass
        return dict(identity, protocolVersion=PROTOCOL_VERSION, runtimeID=self.runtime_id,
                    ancestorPIDs=ancestor_pids(), parentPID=os.getppid(), nativePID=self.process.pid,
                    activeHome=str(Path(self.active_home).resolve()), providerPreserving=True,
                    identityKnown=confirmed, initialized=self.initialized, gated=self.gated,
                    runningTurns=len(self.turns), runtimeVersion=self.runtime_version,
                    canSwitch=self.runtime_version in VERIFIED_RUNTIMES and confirmed and not self.gated and not self.selection_dirty,
                    rateLimits=self.latest_limits)

    def control(self, request):
        method = request.get('method')
        params = request.get('params') or {}
        if method == 'status':
            return self.status()
        if not self.initialized:
            raise BridgeError('unavailable', 'Codex has not completed initialization.')
        lease = params.get('lease')
        if method == 'prepare':
            if self.runtime_version not in VERIFIED_RUNTIMES:
                raise BridgeError('unavailable', 'Live handoff has not been verified for this Codex runtime version.')
            if not isinstance(lease, dict) or self.runtime_id not in [p['runtimeID'] for p in lease.get('participants', [])]:
                raise BridgeError('conflict', 'This runtime is not a transaction participant.')
            with self.condition:
                if self.gated or self.indeterminate:
                    raise BridgeError('indeterminate' if self.indeterminate else 'conflict', 'Another account operation needs confirmation.')
                self.lease = lease
                self.gated = True
                self.gate_generation += 1
                generation = self.gate_generation
            watchdog = threading.Timer(max(0, lease['deadlineUnixMs'] / 1000 - time.time()), self.expire_gate, args=(generation,))
            watchdog.daemon = True
            watchdog.start()
            try:
                self.wait_boundary()
                expected = credential(params['profileHome'])
                actual = self.rpc('getAuthStatus', {'includeToken': True, 'refreshToken': False})
                self.check_lease(lease)
                if not same_identity(expected, actual.get('authToken') or ''):
                    raise BridgeError('identityMismatch', 'The connected runtime has a different sign-in. Refresh accounts and retry.')
                self.known_tokens = expected
            except Exception:
                if not self.mutating:
                    self.release()
                raise
            return {'runtimeID': self.runtime_id}
        if method == 'select':
            self.check_lease(lease)
            home = params['profileHome']
            tokens = credential(home)
            self.wait_boundary()
            self.check_lease(lease)
            self.mutating = True
            self.selection_dirty = True
            try:
                self.rpc('account/login/start', {'type': 'chatgptAuthTokens', 'accessToken': tokens['access_token'], 'chatgptAccountId': tokens['account_id']})
                self.check_lease(lease)
                actual = self.rpc('getAuthStatus', {'includeToken': True, 'refreshToken': False})
                self.check_lease(lease)
                if not secrets.compare_digest(actual.get('authToken') or '', tokens['access_token']):
                    raise BridgeError('indeterminate', 'The running Codex process did not confirm the selected account.')
                self.selected_home, self.known_tokens = home, tokens
                return {'runtimeID': self.runtime_id, 'accountID': tokens['account_id']}
            except Exception:
                self.indeterminate = True
                raise BridgeError('indeterminate', 'The running account could not be confirmed.') from None
            finally:
                self.mutating = False
        if method in ('complete', 'cancel'):
            if self.lease != lease:
                raise BridgeError('conflict', 'The transaction participant identity changed.')
            # Complete is allowed only while the lease is live. Cancellation reconciles after expiry too.
            if method == 'complete':
                self.check_lease(lease)
            home = params.get('activeHome', self.active_home)
            expected = credential(home)
            with self.condition:
                if self.mutation_requests:
                    raise BridgeError('indeterminate', 'An account operation is still awaiting native confirmation.')
            saved_lease = self.lease
            if method == 'cancel':
                self.lease = None
            try:
                actual = self.rpc('getAuthStatus', {'includeToken': True, 'refreshToken': False})
                if method == 'complete':
                    self.check_lease(lease)
                if not same_identity(expected, actual.get('authToken') or ''):
                    raise BridgeError('indeterminate', 'The running and saved account differ. Reconnect Codex before continuing.')
                self.active_home, self.selected_home, self.known_tokens = home, home, expected
                self.indeterminate = False
                self.selection_dirty = False
                self.release()
                self.lease = None
                return {'runtimeID': self.runtime_id, 'accountID': expected['account_id']}
            except Exception:
                self.lease = saved_lease
                self.indeterminate = True
                raise BridgeError('indeterminate', 'The running and saved account could not be reconciled.') from None
        raise BridgeError('conflict', 'Unknown bridge operation.')

    def refresh(self, message):
        import tempfile
        try:
            with self.condition:
                while self.gated and not self.closed:
                    self.condition.wait(0.1)
                if self.closed or self.indeterminate or self.known_tokens is None:
                    raise RuntimeError('The running account needs confirmation.')
            home = Path(self.active_home)
            with private_lock(home / '.switcher-auth.lock'), private_lock(home / 'auth.lock'), private_lock(home / 'auth.json.lock'):
                before = (home / 'auth.json').read_bytes()
                current = credential(home)
                if not same_identity(self.known_tokens, current['access_token']):
                    raise RuntimeError('The active sign-in changed.')
            # Refresh a snapshot; the native refresh process must never overwrite a newer external login.
            with tempfile.TemporaryDirectory(prefix='switcher-renewal-') as temporary_home:
                copy = Path(temporary_home) / 'auth.json'
                copy.write_bytes(before)
                copy.chmod(0o600)
                real = os.environ['CODEX_SWITCHER_REAL_CLI']
                environment = dict(os.environ, CODEX_HOME=temporary_home, CODEX_CLI_PATH=real)
                requests = [
                    {'id': 1, 'method': 'initialize', 'params': {'clientInfo': {'name': 'switcher_refresh', 'version': '0.2'}}},
                    {'method': 'initialized'},
                    {'id': 2, 'method': 'account/read', 'params': {'refreshToken': True}},
                ]
                with subprocess.Popen([real, 'app-server', '-c', 'cli_auth_credentials_store="file"', '-c', 'features.apps=false', '-c', 'features.plugins=false'], env=environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as child:
                    for request in requests:
                        child.stdin.write(json.dumps(request).encode() + b'\n')
                    child.stdin.flush()
                    timer = threading.Timer(15, child.terminate)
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
                tokens = credential(temporary_home)
                with self.operation_lock, private_lock(home / '.switcher-auth.lock'), private_lock(home / 'auth.lock'), private_lock(home / 'auth.json.lock'):
                    if self.closed or self.gated or self.indeterminate or str(home) != self.active_home or not same_identity(current, tokens['access_token']):
                        raise RuntimeError('The renewed account identity changed.')
                    if (home / 'auth.json').read_bytes() != before:
                        raise RuntimeError('The active sign-in changed during renewal.')
                    # Both cooperating writers and native auth storage are locked through the CAS.
                    write_private_json(home / 'auth.json', json.loads(copy.read_text()))
                    self.known_tokens = tokens
                    self.send({'id': message['id'], 'result': {'accessToken': tokens['access_token'], 'chatgptAccountId': tokens['account_id']}})
        except Exception:
            if not self.closed:
                try:
                    self.send({'id': message['id'], 'error': {'code': -32000, 'message': 'Account sign-in could not be renewed. Reconnect this account before continuing.'}})
                except OSError:
                    pass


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
            # Native WebSocket requests include Origin; 426 selects its supported HTTP fallback.
            if self.headers.get('Upgrade', '').lower() == 'websocket':
                self.send_error(426, 'Use HTTPS streaming')
                return
            if self.headers.get('Origin') or not self.headers.get('Authorization'):
                self.send_error(403)
                return
            path = urllib.parse.urlsplit(self.path)
            if path.scheme or path.netloc or not path.path.startswith('/') or path.path.startswith('//') or any(
                part in ('.', '..') for part in urllib.parse.unquote(path.path).split('/')
            ):
                self.send_error(404)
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
            with bridge.condition:
                admitted = not (self.command == 'POST' and path.path in ('/responses', '/responses/compact')) or bridge.admission(thread, hashlib.sha256(body or b'').hexdigest())
                if admitted:
                    bridge.forwarding += 1
            if not admitted:
                data = json.dumps({'error': {'type': 'server_error', 'message': f'Waiting for account handoff ({bridge.gate_generation})'}}).encode()
                self.send_response(503)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Retry-After', str(RETRY_SECONDS))
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            response = None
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


def write_private_json(path, value):
    import tempfile
    descriptor, temporary = tempfile.mkstemp(prefix='.switcher-', dir=path.parent)
    try:
        with os.fdopen(descriptor, 'w') as output:
            json.dump(value, output)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def call_runtime(path, request, timeout=CONTROL_SECONDS):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(timeout)
        client.connect(str(path))
        client.sendall(json.dumps(request).encode() + b'\n')
        with client.makefile('rb') as stream:
            result = json.loads(stream.readline(1024 * 1024))
        if 'error' in result:
            error = result['error']
            raise BridgeError(error.get('code', 'indeterminate'), error.get('message', 'The runtime operation failed.'))
        return result['result']


def runtime_paths():
    paths = []
    for path in sorted(bridge_directory().glob('*.sock')):
        try:
            if path.stem.isdigit():
                os.kill(int(path.stem), 0)
            paths.append(path)
        except ProcessLookupError:
            path.unlink(missing_ok=True)
    return paths


def control_all(request):
    method = request.get('method')
    params = request.get('params') or {}
    directory = bridge_directory()
    if method == 'status':
        results = []
        for path in runtime_paths():
            try:
                results.append(call_runtime(path, request, timeout=3))
            except (ConnectionRefusedError, FileNotFoundError):
                path.unlink(missing_ok=True)
        return results
    manifest = directory / 'transaction.json'
    with private_lock(directory / 'transaction.lock', timeout=CONTROL_SECONDS):
        participants = None
        if method == 'prepare':
            if manifest.exists():
                raise BridgeError('conflict', 'A previous account transaction needs reconciliation.')
            statuses = [(path, call_runtime(path, {'method': 'status'})) for path in runtime_paths()]
            if not statuses:
                raise BridgeError('unavailable', 'No connected Codex runtime. Connect Codex from Settings.')
            if not all(status['canSwitch'] for _, status in statuses):
                raise BridgeError('unavailable', 'A connected runtime needs account confirmation.')
            lease = {'transactionID': params.get('transactionID') or secrets.token_hex(16),
                     'participants': [{'runtimeID': status['runtimeID'], 'socketPath': str(path), 'nativePID': status['nativePID']} for path, status in statuses],
                     'deadlineUnixMs': int((time.time() + TRANSACTION_SECONDS) * 1000)}
            write_private_json(manifest, dict(lease, phase='preparing'))
        else:
            lease = params.get('lease')
            if manifest.exists() and method == 'cancel' and lease is None:
                recorded = json.loads(manifest.read_text())
                if params.get('transactionID') == recorded.get('transactionID'):
                    lease = {key: recorded[key] for key in ('transactionID', 'participants', 'deadlineUnixMs')}
            if method == 'cancel' and not manifest.exists():
                if lease is None:
                    return []
                participants = []
                for participant in lease['participants']:
                    try:
                        os.kill(participant['nativePID'], 0)
                        participants.append(participant)
                    except ProcessLookupError:
                        pass
                if not participants:
                    return []
            if not isinstance(lease, dict) or (not manifest.exists() and participants is None):
                raise BridgeError('indeterminate', 'The account transaction is unavailable.')
            if manifest.exists():
                recorded = json.loads(manifest.read_text())
                if any(recorded.get(key) != lease.get(key) for key in ('transactionID', 'participants', 'deadlineUnixMs')):
                    raise BridgeError('conflict', 'The account transaction identity changed.')
            if method not in ('select', 'complete', 'cancel'):
                raise BridgeError('conflict', 'Unknown account transaction operation.')
            if manifest.exists():
                write_private_json(manifest, dict(lease, phase=method))
        forwarded = {'method': method, 'params': dict(params, lease=lease)}
        def call(participant):
            result = call_runtime(participant['socketPath'], forwarded)
            if result.get('runtimeID') != participant['runtimeID']:
                raise BridgeError('indeterminate', 'A connected runtime was replaced during the transaction.')
            return result
        try:
            participants = participants if participants is not None else lease['participants']
            with concurrent.futures.ThreadPoolExecutor(max_workers=len(participants)) as executor:
                results = list(executor.map(call, participants))
        except Exception as error:
            if method == 'prepare':
                for participant in lease['participants']:
                    try:
                        call_runtime(participant['socketPath'], {'method': 'cancel', 'params': dict(params, lease=lease)}, timeout=20)
                    except Exception:
                        pass
                manifest.unlink(missing_ok=True)
            code = error.code if isinstance(error, BridgeError) else 'indeterminate'
            raise BridgeError(code, str(error) if isinstance(error, BridgeError) else 'A transaction participant disconnected. The running account needs confirmation.') from None
        if method in ('complete', 'cancel'):
            manifest.unlink(missing_ok=True)
        return lease if method == 'prepare' else results


def run_bridge(real, arguments, upstream='https://chatgpt.com/backend-api/codex'):
    from http.server import ThreadingHTTPServer
    bridge = Bridge()
    http = ThreadingHTTPServer(('127.0.0.1', 0), proxy_handler(bridge, upstream))
    http.daemon_threads = True
    threading.Thread(target=http.serve_forever, daemon=True).start()
    overrides = {
        'openai_base_url': f'http://127.0.0.1:{http.server_port}',
    }
    child_args = list(arguments)
    for key, value in overrides.items():
        child_args += ['-c', key + '=' + json.dumps(value)]
    environment = dict(os.environ, CODEX_CLI_PATH=real)
    try:
        parent_pid = environment.get('CODEX_MCP_PARENT_PID', '')
        if re.fullmatch(r'[0-9]+', parent_pid) and int(parent_pid) == os.getppid():
            bindings = json.loads(environment.get('CODEX_MCP_PARENT_BINDING', ''))
            # Python's decoder also accepts NaN/Infinity, which native JSON rejects.
            json.dumps(bindings, allow_nan=False)
            entries = bindings if isinstance(bindings, list) else [bindings]
            if any(isinstance(entry, dict)
                   and all(isinstance(entry.get(key), str) for key in ('plugin_id', 'server_name', 'id', 'path'))
                   and type(entry.get('pid')) is int and 0 < entry['pid'] <= 2147483647
                   and Path(entry['path']).is_absolute() for entry in entries):
                # Relay the immediate launcher identity; the native child still authenticates the socket owner.
                environment['CODEX_MCP_PARENT_PID'] = str(os.getpid())
    except (ValueError, RecursionError):
        pass
    socket_path = bridge_directory() / (str(os.getpid()) + '.sock')
    class Control(socketserver.StreamRequestHandler):
        def handle(self):
            try:
                request = json.loads(self.rfile.readline(65536))
                with bridge.operation_lock:
                    response = {'result': bridge.control(request)}
            except Exception as error:
                # Protocol errors describe operations, never raw server/token responses.
                response = {'error': {'code': error.code if isinstance(error, BridgeError) else 'indeterminate', 'message': str(error) if isinstance(error, RuntimeError) else 'The bridge operation failed.'}}
            try:
                self.wfile.write(json.dumps(response).encode() + b'\n')
            except OSError:
                pass

    class Server(socketserver.ThreadingUnixStreamServer):
        daemon_threads = True
    # Register before prepare snapshots participants; new engines wait until credential commit.
    while True:
        startup_lock = private_lock(bridge_directory() / 'transaction.lock', timeout=CONTROL_SECONDS)
        startup_lock.__enter__()
        manifest = bridge_directory() / 'transaction.json'
        if not manifest.exists():
            break
        recorded = json.loads(manifest.read_text())
        alive = False
        for participant in recorded['participants']:
            try:
                os.kill(participant['nativePID'], 0)
                alive = True
            except ProcessLookupError:
                pass
        if not alive:
            # A full reconnect can recover an abandoned lease once every old engine has exited.
            manifest.unlink()
            break
        startup_lock.__exit__(None, None, None)
        if time.time() * 1000 >= recorded['deadlineUnixMs']:
            http.shutdown()
            http.server_close()
            raise BridgeError('indeterminate', 'A previous account switch needs reconciliation before connecting Codex.')
        time.sleep(0.1)
    try:
        bridge.process = subprocess.Popen([real] + child_args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=None, env=environment)
        control = Server(str(socket_path), Control)
        os.chmod(socket_path, 0o600)
        threading.Thread(target=control.serve_forever, daemon=True).start()
    except BaseException:
        if bridge.process is not None:
            bridge.process.terminate()
            bridge.process.wait(timeout=5)
        http.shutdown()
        http.server_close()
        raise
    finally:
        startup_lock.__exit__(None, None, None)
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: bridge.process.terminate() if bridge.process.poll() is None else None)
    stopped = threading.Event()
    wake_read, wake_write = os.pipe()

    def desktop_input():
        buffered = b''
        try:
            while not stopped.is_set():
                ready, _, _ = select.select([sys.stdin.fileno(), wake_read], [], [])
                if wake_read in ready:
                    break
                chunk = os.read(sys.stdin.fileno(), 65536)
                if not chunk:
                    break
                buffered += chunk
                while b'\n' in buffered:
                    line, buffered = buffered.split(b'\n', 1)
                    line += b'\n'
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
        except (OSError, ValueError, AttributeError, TypeError):
            if bridge.process.poll() is None:
                bridge.process.terminate()
        finally:
            try:
                bridge.process.stdin.close()
            except OSError:
                pass
    input_thread = threading.Thread(target=desktop_input)
    input_thread.start()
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
        stopped.set()
        os.write(wake_write, b'x')
        input_thread.join(timeout=5)
        os.close(wake_read)
        os.close(wake_write)
        for reply in list(bridge.pending.values()):
            try:
                reply.put_nowait({'error': {'message': 'The runtime exited.'}})
            except queue.Full:
                pass
        for worker in bridge.workers:
            worker.join(timeout=20)
        control.shutdown()
        control.server_close()
        socket_path.unlink(missing_ok=True)
        http.shutdown()
        http.server_close()
        if bridge.process.poll() is None:
            bridge.process.terminate()
            bridge.process.wait(timeout=5)


def main():
    if sys.argv[1:2] == ['--control']:
        try:
            result = {'result': control_all(json.load(sys.stdin))}
        except Exception as error:
            result = {'error': {'code': error.code if isinstance(error, BridgeError) else 'indeterminate', 'message': str(error) if isinstance(error, RuntimeError) else 'The connected runtime is unavailable.'}}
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
