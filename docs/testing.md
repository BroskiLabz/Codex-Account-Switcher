# Testing

Run supported checks from the repository root:

```sh
./scripts/run-tests.sh
/usr/bin/python3 -m unittest discover -s scripts/tests -p 'test_bridge.py' -v
node --test scripts/tests/*.test.mjs
./scripts/package-local-app.sh
```

The Swift suites cover account persistence, quota decisions, credential transactions, subprocess transport, macOS setup state, and UI layout. The Python suite uses isolated fixtures. Release configuration tests check the supported version sources and CI packaging surface; omitted upstream Windows and website projects are not test dependencies.

Persistent setup tests use temporary files and an injected launchctl runner. They cover repeated installation, ordinary process reopen, owned removal without Codex installed, custom-override conflicts, changed files, activation rollback, permissions, and generated launcher PID/native fallback behavior. They never register the production launch agent, change the real `CODEX_CLI_PATH`, or restart Desktop. A separate disposable marker application establishes macOS GUI launch-environment inheritance; that proof does not establish login-restoration ordering or real-account handoff.

The native integration check needs a compatible installed Codex engine:

```sh
/usr/bin/python3 scripts/test-runtime-handoff.py
```

It persists a normal `openai` chat, resumes it through the bridge, switches accounts in the same turn around one tool execution, and reuses the chat through an ordinary unconnected engine. It also checks closed-input shutdown. All credentials and the backend are synthetic and isolated in temporary profiles. Set `CODEX_TEST_BINARY` to choose a particular compatible bundled executable.

The shared [status fixture](../scripts/fixtures/bridge-v2-status.json) is checked against Python's actual status response and Swift's Desktop readiness predicate. Deterministic transaction tests cover expiry, late native responses, credential conflicts, and unknown-account recovery; their passing does not establish every concurrent tool path.

Passing mock integration and packaged signature checks does not verify Desktop GUI behavior or live backend acceptance. Real-account handoff, token rotation against the service, account-bound history, advanced tools, remote environments, and long concurrent workloads must be reported separately. Do not run them automatically against a user's active Desktop.
