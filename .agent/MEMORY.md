# Verified baseline

- Baseline main: `973cf3784d735e85368e5947868573d42141dd481c0b953a1f2e440aa7fab817`; clean checkout; origin BroskiLabz/Codex-Account-Switcher. SHA-256 Git objects required by remote.
- Installed Desktop `/Applications/ChatGPT.app`, bundle `com.openai.codex`, app 26.1201.41126, native engine `0.174.0-alpha.17`. CLI on PATH is a different version; use bundled executable for target experiments.
- Last audit: 181 Swift tests, 20 Python tests, native new-chat mock handoff pass; JavaScript suite 9 pass / 3 fail due omitted upstream files. Passing suites missed target failures.
- Actual Desktop log: existing chat resume rejected because provider changed `openai` -> `switcher-openai`.
- Actual Python crash reports: `_enter_buffered_busy` during `_Py_Finalize`, daemon thread blocked in buffered stdin. Seen with Python 3.9 and 3.14; version change is not the root fix.
- FORCE_CLI globally disables Desktop websocket routing; local and durable hosts became stdio and cloud history reported unsupported originator filtering.
- Isolated core probes reproduced newer saved auth overwritten by old global auth, external C login overwritten by B after prepare, and failed rollback leaving engine B while UI confirms A.
- Isolated bridge probes reproduced same-workspace different-person refresh overwrite and successful select after barrier expiry.
- 97.1% used -> 2.9% remaining -> rounded 3 -> missed 3% switch.
- Timing: client 55s; server prepare up to60s/select up to75s; disconnect does not cancel server operation. Participants rediscovered separately each phase.
- AccountStore parse gaps21-661,690 and CodexClient449-587,784,1254 require direct source reads. Graph generation at audit 2026-12-06T15:13:36Z, project Users-pernavjain-Documents-codex_account_switcher.

# Repair checkpoint

- Integrated code `432f159d97819d5c31ea232580ae6817f306f0969d31bbc226db2ab96013e36d`; all audited local repairs independently reviewed. Full Swift207/22suites, Python38, release3 and final native persisted-chat handoff passed. Release app rebuilt and signature verified. See reports/final-verification.md.
- Live Desktop/two-account acceptance remains outstanding. No real auth mutation or live restart performed. Repair branch is local and unpushed.

# Live startup follow-up

- The user-approved manual Desktop restart exposed two bugs: readiness depended on an optional notification, and the wrapper invalidated native MCP parent bindings. Both are repaired in `111f649` and `a9886fc`. Independent review, 45 Python tests, native handoff, native MCP binding probe, and the updated signed package passed. No Swift production source changed since the 207-test run.
- The running helper still has the old code. The next manual action is **Set up automatic switching → Restart Codex** again. Existing approval remains valid. After the user continues, verify initialized/identityKnown/canSwitch and restored MCP tools before any real handoff.
- The original account selection and active credential person/workspace are preserved. The private checkpoint and compiled production-service QA driver are under ignored `.gravitas/sessions/live-desktop-test`.
- Execute the driver only after healthy readiness, with its explicit `--execute` flag and a fresh private configuration. It must run detached: a synchronous prepare inside an active chat tool call deadlocks its own request barrier. Never force recovery from an unknown lease or overwrite an external account change.

# Persistent setup in progress

- User reports one-time setup is lost on ordinary Codex reopen. Existing code only set NSWorkspace per-launch environment. New task PSET uses a guarded owned per-user LaunchAgent to apply one CODEX_CLI_PATH at login and private Python launcher/helper independent of companion bundle location. No real CODEX environment change or live restart is performed in feature tests.
- Independent temp-marker LaunchServices experiments proved process-only env does not persist, launchd GUI env reaches ordinary fresh processes, and the applying agent can already have exited0. All temporary keys/jobs removed. Real Codex reopen and login/reboot remain separate unexecuted target gates.

# Persistent setup local acceptance

- PSET implementation `67f41dc` plus no-restart healthy migration `84cea7e` are integrated. Final full Swift233/23suites passed (two optional skipped), release3 checks passed, signed app rebuilt/verified. Independent source reviews accepted ownership/CAS/repair paths and migration.
- Ordinary-launch fixture proof and exact generated-launcher native MCP binding proof passed. Production CODEX_CLI_PATH/LaunchAgent were not installed by tests; no live Codex restart or account change. User activates the new persistent mechanism via Setup once after reopening updated companion; healthy connected Desktop can migrate without restart. See reports/persistent-setup-verification.md.
- Real Codex persistent install/reopen and logout/reboot remain unexecuted. Login restored-app ordering, moving Codex path and manually deleting the launcher remain explicit limits. No push was requested for this task.

- 2026-12-07 CONNECT: persistent setup Connecting was a Foundation waitUntilExit deadlock after async thread hopping, reproduced with harmless commands. Fix31a2909 shares bounded synchronous background runner across launchctl/preflight; full244 tests and signed build pass. Current companion still needs quit/reopen because desktop control cannot select its menu-bar app. See reports/connecting-setup-hang.md.

- 2026-12-07: v0.3.0 Apple Silicon release candidate: BroskiLabz publisher, user-approved monochrome actual-Codex-symbol cards/arrows. Safe free DMG+checksum builder, stale SwiftPM resource cleanup, explicit CLT/Gatekeeper requirements. Final local244Swift/45Python/13Node/native+25artifact checks pass. Public-use OpenAI mark permission not established; no notarization/fresh-Mac acceptance. See reports/macos-release-0.3.0.md.

- 2026-12-07: v0.3.0 experimental macOS release published at https://github.com/BroskiLabz/Codex-Account-Switcher/releases/tag/v0.3.0. Public DMG SHA-256 55d59080a3193b6f141640f71e5393ecad2b9fa33df698b7bc0f2c2e760ecdb5 verified via unauthenticated download and portable checksum. Updated main CI47767824156 passed247Swift/45Python/13Node after test-only bounded fixture hardening. Source tag/runtime unchanged; known trust/compatibility/target limits retained.
