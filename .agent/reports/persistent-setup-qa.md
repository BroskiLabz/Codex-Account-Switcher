# Persistent setup: independent QA and security review

Task: PSET-Q. Reviewer owns this report only; no production sources edited.

Executed 2026-12-07, macOS 26.6.2 (25G83), baseline `a44ebd74658650190ada7806902e53668117f1d50b85d580e39ca36e9c6a01f4`.

## Acceptance criteria

1. A new ordinary Codex launch inherits the setup without an explicit `NSWorkspace.OpenConfiguration.environment` and without the companion supplying that launch. Setup-launch success alone is insufficient.
2. Effective Ready still requires a current Desktop PID, the verified native runtime version, initialized/canSwitch/identityKnown, and matching person/workspace/home. A saved setup flag alone never enables automation.
3. Installation owns exactly its generated helper, manifest and LaunchAgent. A pre-existing custom CLI override or conflicting job/file is preserved or rejected before mutation; repeated install is idempotent. Removal compares current values before restoring and preserves third-party changes.
4. Failed/partial installation cannot leave an untracked active override. Failed cleanup is visible and retryable. Missing helper/app/Python and future unsupported native versions fail closed for automation, while recovery can open the native application.
5. Normal reopen survives companion exit. RunAtLoad is intended to reapply at login; login/reboot must be reported separately unless executed. Renamed/moved/upgraded app paths are rediscovered or reported as requiring repair.
6. No Codex bundle modification/resigning, shell startup edits, global FORCE_CLI, global REAL_CLI, signing/peer-auth relaxation, or credential exposure. Generated executable/configuration is private to the user. Explain the single GUI-session CLI override's scope and removal in user documentation.
7. Turning automatic account switching off and removing persistent setup are distinct actions with clear UI behavior. Removal/open-normally must not silently reconnect on the next ordinary launch.

## Ordinary-launch experiment: VERIFIED

Parent approved a temporary unsigned AppKit fixture and one random, harmless `SWITCHER_PERSISTENCE_TEST_*` key, including a temporary GUI-domain RunAtLoad LaunchAgent. No production CODEX variables, real app restart, account operation, credentials, Desktop configuration, or UI automation were used.

The compiled fixture emits only its PID and the exact test marker, runs `NSApplication` briefly to allow launch completion, then exits. A separate launcher calls `NSWorkspace.openApplication`; ordinary cases construct `OpenConfiguration()` without assigning its environment. The LaunchServices cases use `/usr/bin/open -n -W`. Every fixture instance fully exits before the next launch; all seven PIDs differ.

| Case | Launcher | Explicit launch environment | PID | Marker |
| --- | --- | --- | --- | --- |
| Baseline | NSWorkspace | unset | 96478 | absent |
| Positive control | NSWorkspace | test marker only | 96557 | present |
| Ordinary reopen after positive control | NSWorkspace | unset | 96559 | absent |
| Ordinary reopen after positive control | LaunchServices/open | unset | 96607 | absent |
| GUI RunAtLoad agent active | NSWorkspace | unset | 96643 | present |
| GUI RunAtLoad agent active | LaunchServices/open | unset | 96720 | present |
| After agent removal/restoration | NSWorkspace | unset | 96729 | absent |

Temporary key: `SWITCHER_PERSISTENCE_TEST_CD5D51B788D64401B3035E2980DAEB2F`.
Temporary label: `test.switcher.persistence.fe87bd9dd37744b0971ac1f1bb9fa311`.

The plist lived only under a temporary directory and was bootstrapped directly into `gui/<uid>`. Its process used `launchctl setenv` for the unique key, then waited with a bounded lifetime. Cleanup compared the current marker to its exact owned value, removed it, and recorded `owned=true, restored=true, prior_absent=true`. `bootout` completed; `launchctl print gui/<uid>/<label>` confirmed the job absent. The final fixture observed nil rather than an empty marker, confirming restoration of absence. No system keys or fixture agent were left active.

Observed tool behavior: `launchctl getenv` returns status 0 with zero output for an absent key; return status alone cannot establish presence. The observed nonempty value was returned with a trailing newline. Preserve raw value semantics in ownership handling rather than assuming a successful command means a configured override.

Parent accepted blank/unset as the same canonical state because Desktop treats a blank override as unset; removal restores that state with `unsetenv`. A foreign nonempty override must still be preserved exactly. The login agent must call the generated launcher's `--apply-environment` guard rather than blindly executing `setenv`, so a later custom override is not overwritten on login.

Key portable commands used: `/usr/bin/xcrun swiftc <temporary-source> -o <temporary-probe>`; `/usr/bin/open -n -W <temporary-app>`; `/bin/launchctl bootstrap gui/<uid> <temporary-plist>`; `/bin/launchctl bootout gui/<uid>/<temporary-label>`. The temporary plist uses `RunAtLoad=true`; the tested child invokes `/bin/launchctl setenv <random-test-key> <random-marker>`. Cleanup invokes `unsetenv` only after comparing the current value to its exact marker. The temporary app/source/plist/output directory was deleted after report capture.

Result: the current per-launch-only integration does not persist. A GUI-session `setenv` applied by a GUI LaunchAgent reaches fresh ordinary LaunchServices/NSWorkspace application launches on this machine. This proves fallback applicability, not that the production integration is installed or that Codex runtime acceptance has been executed.

### Applying process exit: VERIFIED

A narrowly scoped follow-up used a second fresh temporary app and one-shot RunAtLoad agent with `ProgramArguments=["/bin/launchctl", "setenv", <random-test-key>, <random-marker>]`. Before reopening, the selected job's `launchctl print` reported `state = not running`, `last exit code = 0`, and no PID. Only that fixture job was inspected; the whole environment was never printed or parsed.

| Case | Launcher | PID | Marker |
| --- | --- | --- | --- |
| Baseline | LaunchServices/open, no explicit env | 323 | absent |
| After applying process exited | LaunchServices/open, no explicit env | 423 | present |
| After ownership-checked cleanup | LaunchServices/open, no explicit env | 434 | absent |

Unique key `SWITCHER_PERSISTENCE_TEST_CBA749E3016642769576AFEB0184F3AA`; label `test.switcher.persistence.d2d41af32f1147edbcc800fb5f92f2e8`. All three PIDs differed. Exact-owned compare, unset, bootout, absent-job check, and final absent-key check passed; the fresh final fixture observed nil. Temporary files were removed. This demonstrates that the applying helper does not need to stay running for later ordinary launches to inherit the GUI-session override.

### Scoped loaded-job ownership format

A final marker-only temporary Python LaunchAgent established the exact selected-job format needed for ownership checking. It was booted out, its owned marker unset, and files deleted. Sanitized output below substitutes only the temporary directory prefix; tabs are shown as `\t` for clarity:

```text
\tpath = <temporary-root>/temporary agent.plist
\ttype = LaunchAgent
\tstate = not running
\tprogram = /usr/bin/python3
\targuments = {
\t\t/usr/bin/python3
\t\t<temporary-root>/private launcher with spaces
\t\t--apply-environment
\t}
\tlast exit code = 0
```

Arguments are raw unquoted lines; spaces stay intact. The temporary path printed using canonical `/private/var` spelling. Nested resource/jetsam sections also contain type/state fields, so ownership must match exact top-level path, program and argument block indentation rather than loose substring search. Parent accepted this plus owned file hashes for current semantics; no additional environment token probe was needed. The whole GUI environment was never inspected.

## Focused implementation review/test matrix

| Area | Required check |
| --- | --- |
| Existing configuration | absent/nonempty/empty custom override; unrelated job/file; corrupt/unknown manifest; install performs no destructive overwrite |
| Ownership | repeated install; external env/file/job change before repair/removal; restore only exact owned value; retain recovery metadata on failed removal |
| Transaction order | helper/config write failure; plist/bootstrap failure; setenv failure; failure after partial activation; cancellation before approval and after activation |
| Reopen | fresh PID, environment unset, companion not launching process; nil-env OpenConfiguration; LaunchServices/open |
| Readiness | saved installation never implies Ready; wrong native version/person/workspace/home/PID fail closed; stale async check cannot restore old readiness |
| Updates and paths | renamed bundle; missing bundle/native executable/helper; new runtime rejected; stable helper config points at an invalidated executable |
| Removal/off | toggle off does not select accounts; remove setup unsets/restores owned value and bootouts owned job; open normally cannot reapply persistent override |
| Security | single global CODEX_CLI_PATH only; process-local REAL_CLI; no FORCE_CLI; no secret bytes in manifest/plist/logs; private directory/files; trust-boundary validation |
| Lifecycle | launcher works with companion stopped; RunAtLoad plist is valid; real logout/reboot remains a distinct unexecuted target check |

## Local review status

Baseline inspected: DesktopSetup, AppModel setup entry points, SettingsView setup/recovery controls and DesktopSetupTests. Baseline tests correctly cover graceful-restart refusal/failure, preflight no-mutation, transient readiness, PID/identity binding and stale asynchronous readiness; they do not exercise persistence because no persistence service exists yet.

Codebase-memory Verify tier: project `Users-pernavjain-Documents-codex_account_switcher`, generation `2026-12-07T04:13:16Z`. Setup/AppModel/SettingsView/test evidence paths had no recorded coverage issue. Bounded app scope has only an intentionally excluded PNG; the graph is best-effort and direct source reads supplied the reviewed implementation. Implementation worktree review and focused tests are pending integration notification.

Final source review accepted the nil-environment live launch, restart refusal before installation, installation failure before quit, installed-and-verified no-restart path, installed-status gate before readiness and parameterless removal before optional app discovery. The initial missing-app cleanup defect was corrected and has a focused regression test. A saved installed state remains distinct from Ready; closing an installed app reports a waiting state and ordinary new-process refresh verifies it without setup/restart.

Independent cleanup review found and the implementer corrected three concrete draft defects: rollback/removal could overwrite a foreign file changed across an await; activation could adopt a foreign file into a late snapshot; loaded-job repair rejected a missing owned helper. Final code checks exact selected-job path/program/full arguments, rechecks owned files/receipt after awaits, checks each file before rollback/deletion, validates a prior receipt or fresh absence immediately before writes, skips rollback if nothing was changed, and allows missing helper/launcher repair while requiring exact owned agent bytes. The late-agent regression asserts no setenv/bootstrap/bootout and preservation of foreign bytes. Foreign replacement during activation failure and removal is covered by injected-command fixtures.

Generated launcher review: one global CLI override; REAL_CLI is process-local; login refuses a foreign nonempty override; Python runpy preserves launcher PID/native bindings; nonzero native version probe, unverified version, and missing/unreadable bridge use native fallback. No bundle/signing/peer-authorization changes were added. Final focused test result inspection is pending; no source blocker remains in this review's scope.

## Target acceptance

Ordinary launch fixture: VERIFIED, seven initial processes plus three applying-process-exit checks, with ownership-checked cleanup.

Actual Codex persistent install/reopen: NOT PERFORMED. No real Codex restart or new account-handoff test was authorized in this task. Actual logout/login/reboot: NOT PERFORMED. Parent retains these as separate target gates.

Skipped: no production account test, real Desktop restart, logout/reboot, or full suite during implementation work. Risk: global GUI environment changes affect subsequently launched GUI processes; already-running processes can retain inherited values until they restart.

## Final independent recovery review: ACCEPTED

Reviewed recovered implementation commit `23469a798fcabee33033a9c20b446c5a141658c79e864aa8e3e89d47758dcf0f` in `/Users/pernavjain/.codex/worktrees/switcher-persistent/codex_account_switcher`. No production source, real GUI environment, launch agent, credential, or Codex process was changed by this review. Only this QA report was updated.

No source blocker remains in this bounded final review. The final implementation revalidates the original receipt or fresh file absence immediately before writes (`DesktopIntegration.swift:97`), skips rollback before any mutation (`:118`), permits missing owned helpers during loaded-job repair while requiring exact agent bytes (`:91`), preserves the original native restoration baseline across repair (`:76`, `:177`), and rechecks current file ownership through rollback/removal (`:120`, `:145`). Selected loaded-job ownership requires the exact path, Python program, and full argument block (`:234`). Setup launches with a default environment (`DesktopSetup.swift:262`); refresh requires intact persistent setup before PID/identity readiness (`:153`).

The implementer's final `/tmp/persistent-final-targeted.log` was inspected directly: debug build completed; **34 tests in 2 suites passed in 4.775 seconds**. This includes late foreign-agent preservation without setenv/bootstrap/bootout, replacement preservation during activation failure and removal, missing-helper repair, moved-native restoration, ordinary new-process readiness, generated-launcher PID preservation, native fallback, and guarded login application. Tests were not rerun by this reviewer; full integration checks and packaging belong to the Principal.

Codebase-memory Verify tier used project `Users-pernavjain-Documents-codex_account_switcher`, generation `2026-12-07T04:18:55Z`. Exact-path coverage and the complete both-direction AppModel setup trace were checked. The main checkout's graph does not yet contain the two new implementation/test files; their worktree sources were read directly in full, together with the changed setup/UI/docs and relevant AppModel callers. The graph is best-effort, not evidence of complete absence.

Target acceptance stays separate. The ten fresh-process ordinary-launch fixture checks above and generated-production-launcher native MCP checks in [persistent-setup-architecture.md](persistent-setup-architecture.md) were reviewed as prior executed evidence; this reviewer did not repeat them. Actual Codex persistent install/reopen, live account handoff, and logout/login/reboot were **NOT PERFORMED**. Login-restored-app ordering remains unproven.

Skipped: no duplicate Swift run, new marker experiment, real setup installation, Desktop restart, credential operation, or logout/reboot. Risk: the single GUI-session override affects later GUI launches, and login restoration can precede its applying agent; readiness must continue to fail closed for an unconnected process.

## Healthy-connection migration delta: ACCEPTED

Independently reviewed the three-file delta in commit `4b79b5c73de76523a64336acbb81eb4a843b1e5a67ad83db0254b90d430ab744` (`DesktopSetup.swift`, `DesktopSetupTests.swift`, and README). No blocker found. A healthy existing bridge can save missing/repair-needed persistence without a restart; setup checks cancellation after installation and requires the same PID plus a fresh readiness result before reporting Ready. An already installed and ready process remains a no-op. Failed installation exits without quitting. A changed PID falls through to the existing restart approval path; refusal leaves the new process open without quit/launch. The README now accurately makes the restart prompt conditional on connection need.

Direct inspection of the implementer's `/tmp/persistent-migration-targeted.log` confirmed compilation/linking completed and **22 tests in 1 DesktopSetupTests suite passed in 0.249 seconds**. Both missing/repair migration inputs and restart approval/refusal after a changed PID passed, as did the installation-failure and installed-ready regressions. This is an additional focused run, not a combined 22+34 distinct-test count; the earlier 34-test run predates this delta. Full suite and packaging remain the Principal's integration checks.

Skipped: no duplicate test run, production setup installation, environment/job mutation, or real Desktop action. Risk/target limits remain unchanged: real Codex reopen and logout/reboot were not performed, and login restoration can precede the agent.
