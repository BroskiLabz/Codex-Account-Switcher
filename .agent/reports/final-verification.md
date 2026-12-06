# Repair verification

> Subsequent approved live startup exposed LIVE-B16 and LIVE-B17. Both are repaired and independently tested in code revision `a9886fc36f44e0c3e0e2dc3ce8e97913fc741f42018788a6ec4edb28487af11f`; the corrected helper still needs Desktop reload before the A→B→original live test. See [the live startup supplement](live-desktop-preflight.md). The original local checkpoint below remains historical evidence.

Code revision: `432f159d97819d5c31ea232580ae6817f306f0969d31bbc226db2ab96013e36d` on `fix/reliable-account-switching`; recoverable baseline `973cf37`.

Local acceptance **PASS**. Real Desktop/live-service acceptance **NOT PERFORMED**.

## Executed checks

| Check | Result |
|---|---|
| Full integrated Swift suite | 207-test run across 22 suites passed; 2 optional checks skipped |
| Python bridge regressions | 38 passed |
| Supported release checks | 3 passed |
| Bundled native engine `0.174.0-alpha.17` | Persisted openai resume, A→B same turn, one tool execution, preserved output, unchanged native PID, ordinary unconnected reuse, clean shutdown, and workspace-only mismatch rejection passed |
| Release app | Built; ad-hoc signature verified; bundled helper matches source; Sparkle/upstream feed removed |
| Tracked credential-pattern scan / diff check | No matches / passed |

The two skipped Swift checks cover fish login-shell configuration (fish is not installed) and an optional installed-CLI smoke check. The actual bundled engine was exercised separately by the native integration test.

The native check uses complete synthetic credentials, temporary profiles, and loopback services. It does not establish that the live service accepts cross-account history. Separate independent native probes preserved an active 30-second shell session across account selection and proved native `auth.json.lock` interoperability. Independent reviewers accepted the Core and runtime repairs after additional regressions closed readiness/recovery gaps.

## Audit resolution

All B01–B15 items in [the regression matrix](audit-regression-matrix.md) have implementation changes and local evidence. The setup now requests a graceful restart, verifies matching runtime/person/workspace/home identity, and separates saved preference from effective readiness. Existing provider identity and cloud routing configuration are preserved. Credential CAS/generation checks, native sidecar locks, lease cancellation/recovery, and fractional quota decisions replace the audited unsafe paths. Legacy saves use the same reconciliation logic.

The graph coverage check was current and best effort. AccountStore and CodexClient parse gaps were read directly by the implementation and independent review owners; graph cleanliness was not treated as a completeness proof.

## Remaining target gate

Two real accounts in Desktop GUI, live refresh rotation, account-bound encrypted history, other tool capabilities, and long concurrent workloads have not been verified. Windows CNG execution and remote CI execution were also not performed. Unknown or conflicting runtime identity stays unconfirmed; automatic switching remains paused until a verified reconnection.

Do not describe the app as universally bug-free. The tests establish the listed local and isolated-native behaviors. At this initial local checkpoint no user credentials were modified and no live Desktop restart was performed. The later user-approved restart and its two startup findings are recorded in the live supplement. Repairs remain unpushed.

## Reproduce

```sh
./scripts/run-tests.sh
/usr/bin/python3 -m unittest discover -s scripts/tests -p 'test_bridge.py' -v
node --test scripts/tests/*.test.mjs
/usr/bin/python3 scripts/test-runtime-handoff.py
./scripts/package-local-app.sh
```

## Next target check

The remaining acceptance step is a controlled real Desktop restart and A-to-B switch between two registered accounts while a harmless task is active. It must verify GUI readiness, existing-chat resume, cloud-history behavior, account selection, and continued task/tool state. This would close the Desktop application hosting the chat and change its active sign-in, so it is not run as an unattended regression check. Finish active work before initiating setup; quit the old companion, open the rebuilt app, and use **Set up automatic switching…** to reach its explicit **Restart Codex / Later** confirmation.
