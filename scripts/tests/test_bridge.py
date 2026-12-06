import base64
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


def synthetic_token(user='user-a', account='a'):
    payload = {'https://api.openai.com/auth': {'chatgpt_user_id': user, 'chatgpt_account_id': account}}
    return 'header.' + base64.urlsafe_b64encode(json.dumps(payload).encode()).decode().rstrip('=') + '.synthetic'


class FakeProcess:
    pid = 1
    def __init__(self):
        self.stdin = io.BytesIO()


class InitializationTests(unittest.TestCase):
    def setUp(self):
        self.bridge = bridge_module.Bridge(FakeProcess())
        self.bridge.from_desktop({'id': 1, 'method': 'initialize', 'params': {}})
        self.response = {'id': 1, 'result': {'userAgent': 'codex/0.174.0-alpha.17 (macOS)'}}

    def test_successful_reply_initializes_without_client_notification(self):
        self.assertFalse(self.bridge.initialized)
        self.assertTrue(self.bridge.from_codex(self.response))
        self.assertTrue(self.bridge.initialized)
        self.assertEqual(self.bridge.runtime_version, '0.174.0-alpha.17')
        with patch.object(bridge_module, 'credential', side_effect=RuntimeError('No confirmed account')):
            status = self.bridge.status()
        self.assertFalse(status['identityKnown'])
        self.assertFalse(status['canSwitch'])

    def test_unrelated_error_and_malformed_replies_do_not_initialize(self):
        for response in ({'id': 2, 'result': self.response['result']},
                         {'id': 1, 'error': {'message': 'rejected'}},
                         dict(self.response, error={}), dict(self.response, method='unrelated'),
                         *({'id': 1, 'result': value} for value in (None, [], 'invalid', {}, {'userAgent': 17}, {'userAgent': 'codex'}))):
            with self.subTest(response=response):
                self.setUp()
                self.assertTrue(self.bridge.from_codex(response))
                self.bridge.from_desktop({'method': 'initialized'})
                self.assertFalse(self.bridge.initialized)
                self.assertIsNone(self.bridge.runtime_version)

    def test_later_reply_cannot_reuse_a_failed_initialize_id(self):
        self.bridge.from_codex({'id': 1, 'error': {'message': 'rejected'}})
        self.bridge.from_codex(self.response)
        self.assertFalse(self.bridge.initialized)

    def test_optional_notification_is_forwarded_in_either_order(self):
        notification = {'method': 'initialized'}
        for before_reply in (False, True):
            with self.subTest(before_reply=before_reply):
                self.setUp()
                if before_reply:
                    self.bridge.from_desktop(notification)
                    self.assertFalse(self.bridge.initialized)
                self.bridge.from_codex(self.response)
                if not before_reply:
                    self.bridge.from_desktop(notification)
                self.assertTrue(self.bridge.initialized)
                self.assertEqual(json.loads(self.bridge.process.stdin.getvalue().splitlines()[-1]), notification)

    def test_successful_handshake_keeps_runtime_and_identity_switch_gates(self):
        token = synthetic_token()
        self.bridge.rpc = lambda *args, **kwargs: {'authToken': token}
        with patch.object(bridge_module, 'credential', return_value={'access_token': token, 'account_id': 'a'}):
            self.bridge.from_codex({'id': 1, 'result': {'userAgent': 'codex/0.155.1 (macOS)'}})
            status = self.bridge.status()
            self.assertTrue(status['initialized'])
            self.assertTrue(status['identityKnown'])
            self.assertFalse(status['canSwitch'])


class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.bridge = bridge_module.Bridge(FakeProcess())
        self.bridge.initialized = True
        self.bridge.runtime_version = '0.174.0-alpha.17'
        self.lease = {'transactionID': 'a' * 32, 'participants': [{'runtimeID': self.bridge.runtime_id, 'socketPath': '/unused', 'nativePID': self.bridge.process.pid}], 'deadlineUnixMs': int((time.time()+120)*1000)}
        self.bridge.lease = self.lease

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
        with self.assertRaisesRegex(RuntimeError, 'transaction'):
            self.bridge.control({'method': 'select', 'params': {'profileHome': '/unused', 'lease': self.lease}})

    def test_unverified_runtime_is_rejected_before_gating_requests(self):
        self.bridge.runtime_version = '0.155.1'
        with self.assertRaisesRegex(RuntimeError, 'not been verified'):
            self.bridge.control({'method': 'prepare', 'params': {'lease': self.lease, 'profileHome': '/unused'}})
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
            result = self.bridge.control({'method': 'select', 'params': {'profileHome': home, 'lease': self.lease}})
            self.assertEqual(result['accountID'], 'b')
            self.assertEqual(result['runtimeID'], self.bridge.runtime_id)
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
                self.bridge.control({'method': 'select', 'params': {'profileHome': home, 'lease': self.lease}})
            self.assertIsNone(self.bridge.selected_home)

    def test_failed_prepare_releases_waiting_tasks(self):
        self.bridge.turns = {'still-generating'}
        def timeout(*args, **kwargs):
            raise RuntimeError('timeout')
        self.bridge.wait_boundary = timeout
        with self.assertRaisesRegex(RuntimeError, 'timeout'):
            self.bridge.control({'method': 'prepare', 'params': {'lease': self.lease, 'profileHome': '/unused'}})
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

    def test_credential_lock_has_a_bounded_wait(self):
        with tempfile.TemporaryDirectory() as home:
            with patch.object(bridge_module.fcntl, 'flock', side_effect=BlockingIOError):
                with self.assertRaisesRegex(RuntimeError, 'lock in time'):
                    with bridge_module.private_lock(Path(home, 'auth.lock'), timeout=0):
                        self.fail('A held credential lock was acquired')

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

    def test_native_websocket_origin_gets_426_for_http_fallback(self):
        status, _, _ = self.request(headers={'Origin': 'https://chatgpt.com', 'Upgrade': 'websocket', 'Authorization': 'Bearer synthetic'})
        self.assertEqual(status, 426)
        self.assertEqual(self.seen, [])


class TransactionRegressionTests(unittest.TestCase):
    setUp = BridgeTests.setUp
    retry = BridgeTests.retry

    def test_retried_identical_request_needs_one_native_ack(self):
        self.bridge.gated = True
        self.bridge.turns = {'a'}
        self.bridge.admission('a', 'compressed-body-one')
        self.bridge.retry_deadlines['a'] = time.monotonic() - 5
        self.bridge.admission('a', 'compressed-body-one')
        self.assertEqual(self.bridge.unacknowledged['a'], 1)
        self.bridge.from_codex({'method': 'error', 'params': {'threadId': 'a', 'willRetry': True,
            'error': {'additionalDetails': 'Waiting for account handoff (0)'}}})
        self.bridge.wait_boundary(timeout=0)
        self.bridge.admission('a', 'compressed-body-one')
        self.assertNotIn('a', self.bridge.held)
        self.assertEqual(self.bridge.unacknowledged['a'], 1)

    def test_distinct_bodies_and_threads_are_not_deduplicated(self):
        self.bridge.gated = True
        for thread, body in [('a', 'one'), ('a', 'two'), ('b', 'one')]:
            self.bridge.admission(thread, body)
        self.assertEqual(self.bridge.unacknowledged, {'a': 2, 'b': 1})

    def test_wrong_native_pid_cannot_select(self):
        self.bridge.gated = True
        self.lease['participants'][0]['nativePID'] = 12345
        with self.assertRaisesRegex(RuntimeError, 'participant'):
            self.bridge.control({'method': 'select', 'params': {'profileHome': '/unused', 'lease': self.lease}})

    def test_expiry_during_login_never_reports_success_or_releases(self):
        with tempfile.TemporaryDirectory() as home:
            auth = Path(home, 'auth.json')
            auth.write_text(json.dumps({'tokens': {'access_token': 'b', 'account_id': 'b'}}))
            auth.chmod(0o600)
            self.bridge.gated = True
            def rpc(method, params):
                if method == 'account/login/start':
                    self.bridge.expire_gate(self.bridge.gate_generation)
                return {'authToken': 'b'}
            self.bridge.rpc = rpc
            with self.assertRaises(bridge_module.BridgeError) as raised:
                self.bridge.control({'method': 'select', 'params': {'profileHome': home, 'lease': self.lease}})
            self.assertEqual(raised.exception.code, 'indeterminate')
            self.assertTrue(self.bridge.gated)
            self.assertTrue(self.bridge.indeterminate)

    def test_pending_native_mutation_prevents_cancel_release(self):
        with tempfile.TemporaryDirectory() as home:
            auth = Path(home, 'auth.json')
            auth.write_text(json.dumps({'tokens': {'access_token': 'a', 'account_id': 'a'}}))
            auth.chmod(0o600)
            self.bridge.gated = True
            self.bridge.mutation_requests.add('late-native-login')
            with self.assertRaisesRegex(RuntimeError, 'awaiting'):
                self.bridge.control({'method': 'cancel', 'params': {'lease': self.lease, 'activeHome': home}})
            self.assertTrue(self.bridge.gated)
            self.bridge.from_codex({'id': self.bridge.private_prefix + 'late', 'result': {}})
            self.assertTrue(self.bridge.gated)

    def test_completed_selection_stays_held_after_lease_expiry(self):
        self.bridge.gated = True
        self.bridge.selection_dirty = True
        self.bridge.expire_gate(self.bridge.gate_generation)
        self.assertTrue(self.bridge.gated)
        self.assertTrue(self.bridge.indeterminate)

    def test_user_change_in_shared_workspace_cannot_be_refreshed(self):
        import base64
        def token(user):
            payload = {'https://api.openai.com/auth': {'chatgpt_account_id': 'workspace', 'chatgpt_user_id': user}}
            return 'header.' + base64.urlsafe_b64encode(json.dumps(payload).encode()).decode().rstrip('=') + '.sig'
        with tempfile.TemporaryDirectory() as home:
            auth = Path(home, 'auth.json')
            auth.write_text(json.dumps({'tokens': {'access_token': token('alice'), 'account_id': 'workspace'}}))
            auth.chmod(0o600)
            original = auth.read_bytes()
            self.bridge.active_home = home
            self.bridge.known_tokens = {'access_token': token('bob'), 'account_id': 'workspace'}
            replies = []
            self.bridge.send = replies.append
            with patch.object(bridge_module.subprocess, 'Popen') as launched:
                self.bridge.refresh({'id': 'refresh'})
                launched.assert_not_called()
            self.assertEqual(auth.read_bytes(), original)
            self.assertIn('error', replies[0])

    def test_missing_manifest_cannot_forget_a_live_unknown_participant(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, {'CODEX_SWITCHER_BRIDGE_DIR': directory}):
            self.lease['participants'][0]['nativePID'] = os.getpid()
            request = {'method': 'cancel', 'params': {'lease': self.lease, 'activeHome': '/unused'}}
            with patch.object(bridge_module, 'call_runtime', side_effect=FileNotFoundError):
                with self.assertRaises(bridge_module.BridgeError) as raised:
                    bridge_module.control_all(request)
                self.assertEqual(raised.exception.code, 'indeterminate')
            with patch.object(bridge_module, 'call_runtime', return_value={'runtimeID': self.bridge.runtime_id, 'accountID': 'a'}) as called:
                self.assertEqual(bridge_module.control_all(request)[0]['accountID'], 'a')
                self.assertEqual(called.call_args.args[1]['params']['lease'], self.lease)
            self.lease['participants'][0]['nativePID'] = 2147483647
            with patch.object(bridge_module, 'call_runtime') as called:
                self.assertEqual(bridge_module.control_all(request), [])
                called.assert_not_called()

    def test_same_token_does_not_confirm_a_different_workspace_or_missing_person(self):
        token = synthetic_token()
        self.bridge.rpc = lambda *a, **k: {'authToken': token}
        with patch.object(bridge_module, 'credential', return_value={'access_token': token, 'account_id': 'b'}):
            status = self.bridge.status()
            self.assertFalse(status['identityKnown'])
            self.assertFalse(status['canSwitch'])
            self.assertIsNone(status['accountID'])
        self.assertFalse(bridge_module.same_identity({'access_token': 'opaque', 'account_id': 'a'}, 'opaque'))

    def test_unresolved_barrier_or_selection_cannot_report_switch_readiness(self):
        self.bridge.rpc = lambda *a, **k: {'authToken': synthetic_token()}
        with patch.object(bridge_module, 'credential', return_value={'access_token': synthetic_token(), 'account_id': 'a'}):
            self.assertTrue(self.bridge.status()['canSwitch'])
            self.bridge.gated = True
            self.assertFalse(self.bridge.status()['canSwitch'])
            self.bridge.gated = False
            self.bridge.selection_dirty = True
            self.assertFalse(self.bridge.status()['canSwitch'])

    def test_complete_cannot_commit_after_confirmation_crosses_deadline(self):
        with tempfile.TemporaryDirectory() as home:
            auth = Path(home, 'auth.json')
            auth.write_text(json.dumps({'tokens': {'access_token': synthetic_token(), 'account_id': 'a'}}))
            auth.chmod(0o600)
            self.bridge.gated = self.bridge.selection_dirty = True
            def rpc(*args):
                self.bridge.expire_gate(self.bridge.gate_generation)
                return {'authToken': synthetic_token()}
            self.bridge.rpc = rpc
            with self.assertRaises(bridge_module.BridgeError):
                self.bridge.control({'method': 'complete', 'params': {'lease': self.lease, 'activeHome': home}})
            self.assertTrue(self.bridge.gated)
            self.assertTrue(self.bridge.indeterminate)
            # Explicit cancellation reconciles after expiry without another account mutation.
            self.bridge.control({'method': 'cancel', 'params': {'lease': self.lease, 'activeHome': home}})
            self.assertFalse(self.bridge.gated)
            self.assertFalse(self.bridge.indeterminate)

    def test_refresh_snapshot_releases_locks_and_preserves_external_login(self):
        with tempfile.TemporaryDirectory() as home:
            auth = Path(home, 'auth.json')
            auth.write_text(json.dumps({'tokens': {'access_token': synthetic_token(), 'account_id': 'a'}}))
            auth.chmod(0o600)
            self.bridge.active_home = home
            self.bridge.known_tokens = {'access_token': synthetic_token(), 'account_id': 'a'}
            replies = []
            self.bridge.send = replies.append
            class RefreshProcess:
                stdin = io.BytesIO()
                stdout = [b'{"id":2,"result":{}}\n']
                def __enter__(child):
                    return child
                def __exit__(child, *args):
                    pass
                def terminate(child):
                    pass
                def wait(child, **kwargs):
                    return 0
            def launch(*args, **kwargs):
                import fcntl
                for name in ('.switcher-auth.lock', 'auth.lock', 'auth.json.lock'):
                    with open(Path(home, name), 'a') as lock:
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                auth.write_text(json.dumps({'tokens': {'access_token': 'external-c', 'account_id': 'c'}}))
                return RefreshProcess()
            with patch.dict(os.environ, {'CODEX_SWITCHER_REAL_CLI': '/unused'}), patch.object(bridge_module.subprocess, 'Popen', side_effect=launch):
                self.bridge.refresh({'id': 'refresh'})
            self.assertEqual(json.loads(auth.read_text())['tokens']['access_token'], 'external-c')
            self.assertIn('error', replies[0])

    def test_status_matches_versioned_contract_and_app_fixture(self):
        import base64
        schema = json.loads((HELPER.parents[3] / 'scripts/fixtures/bridge-v2.schema.json').read_text())['$defs']['status']
        fixture = json.loads((HELPER.parents[3] / 'scripts/fixtures/bridge-v2-status.json').read_text())
        claims = {'https://api.openai.com/auth': {'chatgpt_user_id': 'user-A', 'chatgpt_account_id': 'workspace-A'}}
        token = 'header.' + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip('=') + '.synthetic'
        self.bridge.runtime_id = 'runtime-1'
        self.bridge.process.pid = 123
        self.bridge.active_home = '/tmp/switcher-readiness-home'
        self.bridge.rpc = lambda *a, **k: {'authToken': token}
        with patch.object(bridge_module, 'credential', return_value={'access_token': token, 'account_id': 'workspace-A'}), patch.object(bridge_module, 'ancestor_pids', return_value=[19, 20]), patch.object(bridge_module.os, 'getppid', return_value=19):
            status = self.bridge.status()
        self.assertEqual(status, fixture)
        self.assertTrue(set(schema['required']) <= set(status))
        types = {'integer': int, 'string': str, 'boolean': bool, 'null': type(None), 'array': list}
        for name, rule in schema['properties'].items():
            expected = rule.get('type')
            if expected:
                self.assertIsInstance(status[name], tuple(types[k] for k in (expected if isinstance(expected, list) else [expected])))
            if 'const' in rule:
                self.assertEqual(status[name], rule['const'])
        self.assertNotIn(token, json.dumps(status))
        self.assertNotIn('pid', status)


class ProcessLifecycleTests(unittest.TestCase):
    def launch_environment(self, metadata):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, metadata, clear=True), \
                patch.object(bridge_module, 'bridge_directory', return_value=Path(home)), \
                patch.object(bridge_module.os, 'getppid', return_value=100), \
                patch.object(bridge_module.os, 'getpid', return_value=200), \
                patch('http.server.ThreadingHTTPServer') as server, \
                patch.object(bridge_module.subprocess, 'Popen', side_effect=OSError('captured launch')) as launch:
            server.return_value.server_port = 123
            with self.assertRaisesRegex(OSError, 'captured launch'):
                bridge_module.run_bridge('/synthetic/codex', ['app-server'])
            return launch.call_args.kwargs['env']

    def test_parent_binding_relay_preserves_binding_bytes_and_socket_owner(self):
        binding = {'plugin_id': 'test@local', 'server_name': 'tools', 'id': 'nonce', 'path': '/tmp/private/mcp', 'pid': 100}
        for value in (binding, [None, binding, {'plugin_id': 'invalid'}]):
            with self.subTest(value=value):
                raw = json.dumps(value, indent=2) + '\n'
                metadata = {'CODEX_MCP_PARENT_PID': '100', 'CODEX_MCP_PARENT_BINDING': raw}
                environment = self.launch_environment(metadata)
                self.assertEqual(environment['CODEX_MCP_PARENT_PID'], '200')
                self.assertEqual(environment['CODEX_MCP_PARENT_BINDING'], raw)
                self.assertEqual(metadata['CODEX_MCP_PARENT_PID'], '100')

    def test_missing_stale_or_malformed_parent_metadata_is_not_upgraded(self):
        binding = {'plugin_id': 'test@local', 'server_name': 'tools', 'id': 'nonce', 'path': '/tmp/private/mcp', 'pid': 100}
        raw = json.dumps(binding)
        invalid = ({}, {'CODEX_MCP_PARENT_PID': '100'}, {'CODEX_MCP_PARENT_BINDING': raw},
                   *({'CODEX_MCP_PARENT_PID': pid, 'CODEX_MCP_PARENT_BINDING': raw}
                     for pid in ('99', 'bad', '-100', '100.0', ' 100', '１００')),
                   *({'CODEX_MCP_PARENT_PID': '100', 'CODEX_MCP_PARENT_BINDING': value}
                     for value in ('{', 'null', '[]', '{}', '[null]', json.dumps(dict(binding, pid=True)),
                                   json.dumps(dict(binding, pid=2147483648)), json.dumps(dict(binding, path='relative')),
                                   json.dumps(dict(binding, id=None)), json.dumps(dict(binding, extra=float('nan'))))))
        for metadata in invalid:
            with self.subTest(metadata=metadata):
                environment = self.launch_environment(metadata)
                self.assertEqual(environment, dict(metadata, CODEX_CLI_PATH='/synthetic/codex'))

    def test_closed_input_and_startup_failure_clean_up_the_socket(self):
        import subprocess
        for executable, success in [('/usr/bin/cat', True), ('/does/not/exist', False)]:
            with self.subTest(executable=executable), tempfile.TemporaryDirectory() as home:
                environment = dict(os.environ, CODEX_HOME=home, CODEX_SWITCHER_BRIDGE_DIR=home)
                if success:
                    child = Path(home, 'native')
                    child.write_text('#!/bin/sh\nexec /bin/cat\n')
                    child.chmod(0o700)
                    executable = str(child)
                runner = "import runpy; m=runpy.run_path(" + repr(str(HELPER)) + "); raise SystemExit(m['run_bridge'](" + repr(executable) + ", []))"
                process = subprocess.run(['/usr/bin/python3', '-c', runner], input=b'', env=environment,
                                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=6)
                self.assertEqual(process.returncode == 0, success, process.stderr.decode())
                self.assertNotIn(b'_enter_buffered_busy', process.stderr)
                self.assertEqual(list(Path(home).glob('*.sock')), [])

    def test_full_reconnect_recovers_an_abandoned_lease_after_all_engines_exit(self):
        import subprocess
        with tempfile.TemporaryDirectory() as home:
            manifest = Path(home, 'transaction.json')
            manifest.write_text(json.dumps({'participants': [{'nativePID': 2147483647}], 'deadlineUnixMs': 0}))
            manifest.chmod(0o600)
            environment = dict(os.environ, CODEX_HOME=home, CODEX_SWITCHER_BRIDGE_DIR=home,
                               CODEX_SWITCHER_REAL_CLI='/usr/bin/true')
            process = subprocess.Popen(['/usr/bin/python3', str(HELPER), 'app-server'], env=environment,
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                self.assertEqual(process.wait(timeout=6), 0, process.stderr.read().decode())
                self.assertFalse(manifest.exists())
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()
                process.stdin.close()
                process.stdout.close()
                process.stderr.close()

    def test_native_exit_while_desktop_stdin_open_does_not_abort_python(self):
        import subprocess
        with tempfile.TemporaryDirectory() as home:
            environment = dict(os.environ, CODEX_HOME=home, CODEX_SWITCHER_BRIDGE_DIR=home,
                               CODEX_SWITCHER_REAL_CLI='/usr/bin/true')
            child = subprocess.Popen(['/usr/bin/python3', str(HELPER), 'app-server'], env=environment,
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                code = child.wait(timeout=6)
                error = child.stderr.read().decode()
                self.assertEqual(code, 0, error)
                self.assertNotIn('_enter_buffered_busy', error)
                self.assertEqual(list(Path(home).glob('*.sock')), [])
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()
                child.stdin.close()
                child.stdout.close()
                child.stderr.close()


if __name__ == '__main__':
    unittest.main()
