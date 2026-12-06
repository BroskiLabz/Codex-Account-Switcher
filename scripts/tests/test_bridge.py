import importlib.util
import io
import json
import os
from pathlib import Path
import tempfile
import threading
import time
import unittest
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest.mock import patch

import sys
sys.dont_write_bytecode = True
HELPER = Path(__file__).resolve().parents[2] / 'Sources/CodexAccountSwitcher/Resources/codex_bridge.py'
spec = importlib.util.spec_from_file_location('codex_bridge', HELPER)
bridge_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge_module)


class FakeProcess:
    pid = 1
    def __init__(self):
        self.stdin = io.BytesIO()


class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.bridge = bridge_module.Bridge(FakeProcess())
        self.bridge.initialized = True
        self.bridge.runtime_version = '0.174.0-alpha.17'

    def retry(self, thread):
        self.assertFalse(self.bridge.admission(thread))
        self.bridge.from_codex({'method': 'error', 'params': {'threadId': thread, 'willRetry': True,
            'error': {'additionalDetails': f'Waiting for account handoff ({self.bridge.gate_generation})'}}})

    def test_every_running_turn_must_acknowledge_the_barrier(self):
        self.bridge.gated = True
        self.bridge.turns = {'a', 'b'}
        self.retry('a')
        with self.assertRaises(RuntimeError):
            self.bridge.wait_boundary(timeout=0)
        self.retry('b')
        self.bridge.wait_boundary(timeout=0)
        self.bridge.admission('a')
        with self.assertRaises(RuntimeError):
            self.bridge.wait_boundary(timeout=0)

    def test_late_acknowledgement_does_not_allow_a_switch_near_the_next_retry(self):
        self.bridge.gated = True
        self.bridge.turns = {'a'}
        self.retry('a')
        self.bridge.retry_deadlines['a'] = time.monotonic() + 0.1
        with self.assertRaises(RuntimeError):
            self.bridge.wait_boundary(timeout=0)

    def test_concurrent_streams_and_pending_turn_admission_block_the_handoff(self):
        self.bridge.gated = True
        self.bridge.turns = {'a'}
        self.retry('a')
        self.bridge.forwarding = 1
        with self.assertRaises(RuntimeError):
            self.bridge.wait_boundary(timeout=0)
        self.bridge.forwarding = 0
        self.bridge.pending_starts[5] = 'b'
        with self.assertRaises(RuntimeError):
            self.bridge.wait_boundary(timeout=0)

    def test_unrelated_retry_cannot_acknowledge_the_switcher_barrier(self):
        self.bridge.gated = True
        self.bridge.turns = {'a'}
        self.bridge.admission('a')
        self.bridge.from_codex({'method': 'error', 'params': {'threadId': 'a', 'willRetry': True,
            'error': {'additionalDetails': 'An unrelated provider error'}}})
        with self.assertRaises(RuntimeError):
            self.bridge.wait_boundary(timeout=0)

    def test_parallel_rejections_need_individual_acknowledgements(self):
        self.bridge.gated = True
        self.bridge.turns = {'a'}
        self.bridge.admission('a')
        self.retry('a')
        with self.assertRaises(RuntimeError):
            self.bridge.wait_boundary(timeout=0)
        self.bridge.from_codex({'method': 'error', 'params': {'threadId': 'a', 'willRetry': True,
            'error': {'additionalDetails': 'Waiting for account handoff (0)'}}})
        self.bridge.wait_boundary(timeout=0)

    def test_queued_turn_is_sent_once_when_the_barrier_releases(self):
        message = {'id': 8, 'method': 'turn/start', 'params': {'threadId': 'a', 'input': []}}
        self.bridge.gated = True
        self.bridge.from_desktop(message)
        self.assertEqual(self.bridge.process.stdin.getvalue(), b'')
        self.bridge.release()
        self.bridge.release()
        self.assertEqual(self.bridge.process.stdin.getvalue().splitlines(), [json.dumps(message, separators=(',', ':')).encode()])

    def test_account_switch_requires_a_barrier(self):
        with self.assertRaisesRegex(RuntimeError, 'barrier'):
            self.bridge.control({'method': 'select', 'params': {'profileHome': '/unused'}})

    def test_unverified_runtime_is_rejected_before_gating_requests(self):
        self.bridge.runtime_version = '0.155.1'
        with self.assertRaisesRegex(RuntimeError, 'not been verified'):
            self.bridge.control({'method': 'prepare'})
        self.assertFalse(self.bridge.gated)

    def test_select_checks_the_running_token_and_never_returns_it(self):
        with tempfile.TemporaryDirectory() as home:
            path = Path(home, 'auth.json')
            path.write_text(json.dumps({'tokens': {'access_token': 'synthetic-b', 'account_id': 'b'}}))
            path.chmod(0o600)
            self.bridge.gated = True
            calls = []
            def rpc(method, params):
                calls.append(method)
                return {'authToken': 'synthetic-b'} if method == 'getAuthStatus' else {}
            self.bridge.rpc = rpc
            result = self.bridge.control({'method': 'select', 'params': {'profileHome': home}})
            self.assertEqual(result, {'accountID': 'b'})
            self.assertEqual(calls, ['account/login/start', 'getAuthStatus'])
            self.assertNotIn('synthetic-b', json.dumps(result))

    def test_mismatched_confirmation_fails(self):
        with tempfile.TemporaryDirectory() as home:
            path = Path(home, 'auth.json')
            path.write_text(json.dumps({'tokens': {'access_token': 'synthetic-b', 'account_id': 'b'}}))
            path.chmod(0o600)
            self.bridge.gated = True
            self.bridge.rpc = lambda *_: {'authToken': 'synthetic-a'}
            with self.assertRaisesRegex(RuntimeError, 'confirm'):
                self.bridge.control({'method': 'select', 'params': {'profileHome': home}})
            self.assertIsNone(self.bridge.selected_home)

    def test_failed_prepare_releases_waiting_tasks(self):
        self.bridge.turns = {'still-generating'}
        def timeout(*args, **kwargs):
            raise RuntimeError('timeout')
        self.bridge.wait_boundary = timeout
        with self.assertRaisesRegex(RuntimeError, 'timeout'):
            self.bridge.control({'method': 'prepare'})
        self.assertFalse(self.bridge.gated)

    def test_old_watchdog_cannot_release_a_new_barrier(self):
        self.bridge.gated = True
        self.bridge.gate_generation = 2
        self.bridge.expire_gate(1)
        self.assertTrue(self.bridge.gated)
        self.bridge.expire_gate(2)
        self.assertFalse(self.bridge.gated)

    def test_private_credential_file_and_directory_are_required(self):
        with tempfile.TemporaryDirectory() as home:
            path = Path(home, 'auth.json')
            path.write_text('{}')
            path.chmod(0o644)
            with self.assertRaisesRegex(RuntimeError, 'private'):
                bridge_module.credential(home)
            with patch.dict(os.environ, {'CODEX_SWITCHER_BRIDGE_DIR': home}):
                Path(home).chmod(0o755)
                with self.assertRaisesRegex(RuntimeError, 'private'):
                    bridge_module.bridge_directory()

    def test_private_rpc_replies_are_not_forwarded_to_desktop(self):
        import queue
        reply = queue.Queue()
        self.bridge.pending['private-test-id'] = reply
        self.assertFalse(self.bridge.from_codex({'id': 'private-test-id', 'result': {'authToken': 'synthetic'}}))
        self.assertEqual(reply.get_nowait()['result']['authToken'], 'synthetic')

    def test_late_private_token_reply_is_suppressed_after_timeout(self):
        self.assertFalse(self.bridge.from_codex({'id': self.bridge.private_prefix + 'expired',
                                               'result': {'authToken': 'synthetic-secret'}}))

    def test_renewed_tokens_match_the_same_user_and_workspace(self):
        import base64
        def token(user, account, nonce):
            value = {'https://api.openai.com/auth': {'chatgpt_user_id': user, 'chatgpt_account_id': account}, 'nonce': nonce}
            return 'header.' + base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip('=') + '.signature'
        expected = {'access_token': token('alice', 'workspace', 'old'), 'account_id': 'workspace'}
        self.assertTrue(bridge_module.same_identity(expected, token('alice', 'workspace', 'new')))
        self.assertFalse(bridge_module.same_identity(expected, token('bob', 'workspace', 'new')))
        self.assertFalse(bridge_module.same_identity(expected, token('alice', 'other-workspace', 'new')))
        self.assertFalse(bridge_module.same_identity(expected, 'malformed'))


class ProxyTransportTests(unittest.TestCase):
    def setUp(self):
        self.seen = []
        seen = self.seen
        class Upstream(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass
            def do_POST(self):
                body = self.rfile.read(int(self.headers.get('Content-Length', '0')))
                seen.append((self.path, body, self.headers.get('Content-Encoding')))
                if self.path.endswith('/redirect'):
                    self.send_response(302)
                    self.send_header('Location', '/never-follow-this')
                    self.end_headers()
                else:
                    self.send_response(200)
                    self.send_header('Content-Type', 'text/event-stream')
                    self.end_headers()
                    self.wfile.write(b'data: first\n\ndata: completed\n\n')
        self.upstream = ThreadingHTTPServer(('127.0.0.1', 0), Upstream)
        self.bridge = bridge_module.Bridge(FakeProcess())
        self.proxy = ThreadingHTTPServer(('127.0.0.1', 0), bridge_module.proxy_handler(
            self.bridge, f'http://127.0.0.1:{self.upstream.server_port}/backend'))
        for server in (self.upstream, self.proxy):
            server.daemon_threads = True
            threading.Thread(target=server.serve_forever, daemon=True).start()

    def tearDown(self):
        for server in (self.proxy, self.upstream):
            server.shutdown()
            server.server_close()

    def request(self, path='/responses', body=b'{}', headers=None):
        connection = http.client.HTTPConnection('127.0.0.1', self.proxy.server_port, timeout=3)
        connection.request('POST', path, body=body, headers=headers or {'Authorization': 'Bearer synthetic'})
        response = connection.getresponse()
        result = response.status, response.read(), response.getheader('Retry-After')
        connection.close()
        return result

    def test_compressed_body_and_stream_are_forwarded_unchanged(self):
        data = b'\x28\xb5\x2f\xfdopaque-compressed-data'
        status, body, _ = self.request(body=data, headers={'Authorization': 'Bearer synthetic', 'Content-Encoding': 'zstd'})
        self.assertEqual(status, 200)
        self.assertEqual(body, b'data: first\n\ndata: completed\n\n')
        self.assertEqual(self.seen, [('/backend/responses', data, 'zstd')])
        self.assertEqual(self.bridge.forwarding, 0)

    def test_browser_requests_and_parent_paths_are_rejected(self):
        self.assertEqual(self.request(headers={'Origin': 'https://example.test', 'Authorization': 'Bearer synthetic'})[0], 403)
        self.assertEqual(self.request(headers={'Content-Type': 'application/json'})[0], 403)
        self.assertEqual(self.request(path='/../outside')[0], 404)
        self.assertEqual(self.seen, [])

    def test_redirect_is_not_followed_and_other_api_routes_are_preserved(self):
        self.assertEqual(self.request(path='/redirect')[0], 502)
        self.assertEqual(len(self.seen), 1)
        self.assertEqual(self.request(path='/realtime/calls')[0], 200)
        self.assertEqual(self.seen[-1][0], '/backend/realtime/calls')

    def test_barrier_returns_native_retry_advice_without_sending_upstream(self):
        self.bridge.gated = True
        status, body, retry = self.request(headers={'Authorization': 'Bearer synthetic', 'thread-id': 'a'})
        self.assertEqual((status, retry), (503, '3'))
        self.assertIn(b'Waiting for account handoff', body)
        self.assertEqual(self.seen, [])


if __name__ == '__main__':
    unittest.main()
