# Testing

Run supported checks from the repository root:

```sh
./scripts/run-tests.sh
/usr/bin/python3 -m unittest discover -s scripts/tests -p 'test_bridge.py' -v
node --test scripts/tests/*.test.mjs
./scripts/package-local-app.sh
```

The Swift suites cover account persistence, quota decisions, credential transactions, subprocess transport, macOS setup state, and UI layout. The Python suite uses isolated fixtures. Release configuration tests check the supported version sources and CI packaging surface; omitted upstream Windows and website projects are not test dependencies.

The native integration check needs a compatible installed Codex engine:

```sh
/usr/bin/python3 scripts/test-runtime-handoff.py
```

It uses temporary profiles and a loopback service. Passing mock integration and packaged signature checks does not verify Desktop GUI behavior or live backend acceptance. Real-account handoff, token rotation against the service, account-bound history, and long concurrent workloads must be reported separately. Do not run them automatically against a user's active Desktop.
