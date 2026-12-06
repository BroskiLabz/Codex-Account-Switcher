# LIVE-QA-1 read-only observer

Prepared for the parent-owned controlled Desktop restart, account A→B handoff, and restoration. This report records the acceptance oracle; it does not claim live acceptance.

## Scope and evidence

Read `.agent/{GOAL,RULES,MEMORY,DECISIONS}.md`, `reports/final-verification.md`, the live checkpoint, and `scripts/fixtures/bridge-v2{.schema,-status}.json`. Used the installed codebase-memory skill at Tier 2, project `Users-pernavjain-Documents-codex_account_switcher`. Graph generation `2026-12-06T17:41:22Z` reported matching metadata and no recorded coverage issue for DesktopSetup.swift, AppModel.swift, LiveRuntimeConnection.swift, codex_bridge.py, and both fixtures. This is a best-effort coverage signal. Relevant snippets and the AppModel wiring were read; no AccountStore/CodexClient conclusions rely on their known parse gaps.

The named separate runtime-v2 contract was not located in this checkout; the versioned fixture/schema supply the protocol evidence. No production source, credentials, settings, applications, or chats were changed by this observer. Existing suites were not rerun.

## Connection and account identity

Capture sanitized status snapshots before the handoff, after B settles, and after restoring the actual starting account. The starting global identity must be established independently of the registry's selected UUID.

DesktopSetup.swift:46 requires a runtime related to the launched Desktop PID through parentPID/ancestorPIDs; protocolVersion 2; nonempty runtimeID; nativePID > 0; runtimeVersion `0.174.0-alpha.17`; providerPreserving, initialized, canSwitch, identityKnown all true; both accountID and userID matching the active profile; and matching canonical activeHome. All related runtimes must satisfy this predicate. AppModel.swift:112 monitors every five seconds; effective automatic switching also requires runtimeIdentityConfirmed.

`Bridge.status` at codex_bridge.py:322 obtains native identity with refresh disabled, compares workspace and user identity with the active home, and returns no credentials. During an in-progress handoff, gated/canSwitch may be temporarily false. Judge the settled state, not that transient snapshot.

PASS: UI reports Ready; matching sanitized status confirms A, then B, then the actual original identity; runtimeID/nativePID do not change across A→B/restoration. Capture only identity match booleans or short stable hashes, never auth JSON/token fields. FAIL: Ready with conflicting user/workspace/home, unknown settled identity, runtime replacement, or restoration mismatch. Registry selection alone is insufficient.

## Existing chat and cloud routing

Open an existing `openai` chat and verify it resumes. Verify the Desktop cloud/history view loads before and after the handoff, if that view is available in this installation. Keep an explicit result for each check.

The connected launch at DesktopSetup.swift:219 supplies CODEX_CLI_PATH and CODEX_SWITCHER_REAL_CLI. `run_bridge` at codex_bridge.py:712 adds only the runtime openai_base_url override and retains CODEX_CLI_PATH for nested calls. Do not infer cloud acceptance from this static configuration or from Ready.

Useful live log evidence: local/durable hosts retain websocket routing; no new provider `openai`→`switcher-openai` resume mismatch; no new cloud `unsupported originator filtering` failure. A local HTTP fallback/426 for native model requests is expected by proxy_handler and is distinct from Desktop cloud-host websocket routing. Missing log errors alone do not prove cloud history persistence or cross-account encrypted-history acceptance.

## Harmless two-phase disposable-chat probe

Phase 1 prompt:

> This is a controlled live handoff test. Remember marker LIVE_QA_20261206. Run exactly this shell command once: `/bin/sh -c 'printf "LIVE_QA_BEGIN\n"; /bin/sleep 30; printf "LIVE_QA_END\n"'`. Do not read or write files, inspect the project, read environment variables, access the network, or run any other tools except waiting for this same command. When it finishes, reply with the marker and its two output lines.

Parent switches A→B after the one command is visibly running (or status shows an active turn) and before sleep completes. Observe exactly one tool invocation and one BEGIN/END output pair, unchanged chat/thread and native PID, and successful post-tool model continuation under confirmed B.

Phase 2 prompt after B is confirmed:

> Without tools, repeat the remembered live-test marker and the two output lines from the command you already ran.

PASS requires a genuine model reply in the same chat, retaining the marker/output, after B is confirmed. This tests actual service/history acceptance rather than a saved profile selection. Record whether the active-turn continuation itself completed under B. Restore the original identity through the parent-owned UI, await the settled readiness oracle, then verify the disposable chat and pre-existing chat remain usable.

## Read-only log/status query hints

Desktop logs are in `~/Library/Logs/com.openai.codex/YYYY/MM/DD/`. At inspection time the newest main-process file was `codex-desktop-6f934caa-5dc7-4f1c-a4bf-d104919dcadc-25807-t0-i1-172841-0.log`; select files by the new launch time/PID after restart. Filter only lines newer than the checkpoint. Return counts and timestamps for allowlisted categories (provider mismatch, originator filtering, native exit, Python finalization, HTTP authorization failure, cloud transport) rather than whole lines/logs. Strip authorization/cookie/token values and query parameters before returning any indispensable excerpt.

For strict read-only status, connect directly to existing `/tmp/codex-switcher-<uid>/*.sock` sockets with a short socket timeout and send `{"method":"status"}\n`; print only the allowlisted status fields above. Do not import/invoke bridge_directory or control_all merely to discover runtimes: they create the directory and status may remove stale sockets. Do not call prepare/select/complete/cancel. With multiple runtimes use Desktop ancestry to identify the participant set, rather than assuming the first socket is the GUI engine.

At most two failed attempts for the same condition. A failure requires a changed hypothesis or a report to the parent. Live status/log observation remains pending parent launch and instruction.

Skipped: full regression reruns, auth/profile content inspection, GUI/account mutations, and unrequested long workloads. Risk: only the executed live observations can establish real service acceptance; this plan and prior isolated tests cannot.
