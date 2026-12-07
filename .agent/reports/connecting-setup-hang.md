# Persistent setup stuck at Connecting

Local fix and verification: PASS. Updated application built. Installed-app reopen and final Codex reconnection: NOT PERFORMED (desktop control cannot reach the menu-bar companion).

## Cause and observed failure

Baseline `163b025` leaves the companion in Connecting after Setup → Restart is approved. A read-only process sample shows `DesktopIntegration.runLaunchctl` blocked in `Process.waitUntilExit()` at line 323, although the launchctl child has exited. Generated setup files and receipt exist, but the launch environment is unset, the owned agent is unloaded, and there is no bridge socket. The native Desktop remains running.

An isolated copy of the original runner reproduces the hang on harmless echo at iteration 17 and read-only launchctl getenv at iteration 10. Both stop before waitUntilExit with isRunning=false after an async thread hop. An external eight-second watchdog kills only the isolated probes. Prior tests mocked this runner, so they missed its real Foundation lifecycle. Startup preflight contains the same pattern.

## Fix and review

Worker commit `ec0a60a` integrated as `31a2909`. Both setup command paths share one synchronous background Process lifecycle. Nonblocking stdout reads prevent pipe backpressure; every read checks a monotonic deadline and cancellation. TERM/KILL cleanup is bounded. No waitUntilExit or asynchronous thread hop remains in either path. Existing ownership-checked installer rollback runs in an awaited uncancelled task so cancellation cannot suppress cleanup. No dependency or setting was added.

Independent review accepted the final source, final-output ordering, cancellation rollback, ownership/CAS protections and Ready conditions. The exact partial setup state is repaired through the existing installer, retaining the receipt and original environment-restoration baseline. No account reset or setup removal is needed.

## Verification

- Supported focused script: 47 tests across 2 suites passed in 7.954 seconds.
- Supported full `scripts/run-tests.sh`: 244 tests across 23 suites passed in 39.599 seconds. Two existing optional tests skipped (fish unavailable and opt-in installed CLI). Build/type checking passed; the only build warnings were duplicate toolchain rpaths. No separate coverage run was performed.
- Actual helper, independently compiled: 101 read-only getenv calls, missing-job print status 113, 100 exact echo calls, missing executable error, 2 MiB intact output with status 7, silent and continuous-output TERM-resistant timeout, and cancellation all passed. Default five-second timeout returned in 5.116 seconds with its child gone. Short-budget timeout/cancellation probes also confirmed child cleanup.
- Focused tests additionally cover 1 MiB output, inherited pipe handles, pre-cancellation, guarded rollback with nil/native baseline, real startup preflight and the exact partial receipt state.
- `scripts/package-local-app.sh` passed. `codesign --verify --deep --strict` passed. All 35 Mach-O code/data sections in the packaged binary match the built executable; signing metadata makes whole-file hashes differ. `git diff --check` passed.
- Graph coverage was checked for both source files and both test files. Known partial indexing ranges in DesktopIntegration.swift were read directly.

Raw swift test encountered the known CLT cross-import overlay issue; the repository-supported script passed. Private reproducer scripts, source hashes and logs are under `.gravitas/sessions/connecting-hang/`. Full local log: `/tmp/switcher-connecting-final-tests.log`; package log: `/tmp/switcher-connecting-package.log`.

## Target status and recovery

The old companion process still runs its previous code; the updated bundle is on disk. Two attempts to select the companion through desktop control timed out. Inventory works but does not expose the menu-bar companion. No alternative UI-control mechanism was used.

The native Desktop process, real launch environment and owned LaunchAgent state remain unchanged. The monitored native auth file content is unchanged. No production account operation was performed.

Next step: quit and reopen only the account switcher, then retry Set up automatic switching. Preserve setup files and saved accounts. A healthy existing bridge can repair persistence without restarting Codex; an unconnected Desktop retains the existing graceful restart prompt. Do not use Remove setup as recovery for this hang. Ready must still be verified by actual bridge checks after the restart.

Remaining platform limit: Process.run itself is an OS spawn call without an application-enforced hard deadline. The observed post-exit wait deadlock is reproduced and fixed; actual installed Desktop reconnection remains unverified.
