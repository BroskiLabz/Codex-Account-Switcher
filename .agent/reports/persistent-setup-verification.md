# Persistent one-time setup verification

Code revision `84cea7e5eaa07f908c6082a8613541aa5243c1d506b07e81141ab36b41077035` on `fix/reliable-account-switching`.

The previous setup only passed environment variables to the process it launched. This implementation saves an owned per-user GUI launch override and guarded login agent, so future ordinary launches inherit the private launcher. It does not modify Codex, change shell profiles, force cloud transports, add a provider, or weaken native MCP authentication.

## Changes

- A private copied bridge and generated Python launcher are installed under Application Support. Only `CODEX_CLI_PATH` is applied to the future GUI launch environment; the real native executable path stays process-local.
- The login agent refuses a foreign nonempty override. Setup, repair, rollback, and removal validate ownership and hashes, recheck across asynchronous operations, and preserve a prior approved native override.
- Ordinary `NSWorkspace` launches no longer supply special per-launch environment. A closed configured Codex reports **Setup saved. Open Codex normally to connect.**
- An already healthy bridge can save the persistent integration without restarting. A changed PID or lost readiness still requires explicit restart approval before any quit.
- Setup removal works even if Codex has moved or been deleted. The menu exposes an explicit removal action; turning automation off leaves the installation intact.
- Native updates outside the verified version, or a missing/unreadable bridge copy, use the native executable with switching unavailable. The companion must run for quota monitoring, but its bundle location is not part of the installed launcher path.

## Executed evidence

| Check | Result |
|---|---|
| Recovered setup/integration regression suites | 34 tests in 2 suites passed |
| Healthy-bridge migration suite | 22 setup tests passed |
| Final integrated Swift run | 233 tests across 23 suites passed; 2 optional checks skipped |
| Supported release checks | 3 passed |
| Ordinary-launch GUI marker experiment | 10 fresh PIDs; per-launch-only value disappeared, LaunchAgent-applied value reached ordinary launches, and completed applying agent was not required to stay alive |
| Generated production launcher with bundled native engine | Direct and generated launcher retained bound MCP transport; stale parent selected fallback; all exited cleanly |
| Independent review | Accepted after ownership, repair, permissions and activation-race regressions were fixed |
| Diff / credential-pattern scan | Passed / no tracked matches |

The two optional Swift checks cover fish login-shell behavior (fish unavailable) and the opt-in installed-CLI smoke check. No Python bridge or handoff protocol source was changed; unrelated bridge/native suites were not repeated. The generated-launcher native MCP proof and ordinary-launch fixture were executed independently and reviewed from their recorded evidence. Graph gaps for the new Swift component were read directly; graph coverage was best effort, not a completeness claim.

## User activation

Reopen the rebuilt companion and choose **Settings → Set up automatic switching…** once to replace the older process-only setup. If the current bridge is already healthy, Codex does not need another restart merely to save persistence. Future normal reopens should connect automatically, and the runtime must pass the same PID/person/workspace checks before automation resumes.

This task did not install the production launch agent or change the user's actual launch environment, settings, credentials, or running Desktop. The fixture tests used disposable non-Codex marker keys, temporary jobs/files and injected runners; all temporary global markers and jobs were removed. The separate previously observed live automatic handoff remains recorded in [live-automatic-handoff.md](live-automatic-handoff.md).

## Target limits

Actual Codex persistent install/reopen and logout/login/reboot were **not performed**. Login RunAtLoad ordering is not guaranteed against macOS restoring Codex first; a process restored before the agent may need one ordinary quit/reopen. Moving Codex requires path repair. Manually deleting the installed launcher can leave a dangling override; use the removal action. Keep the companion running (or its existing launch-at-login preference enabled) for automatic account monitoring.

Changes are committed locally; not pushed.

Release packaging **PASS**. The rebuilt app's ad-hoc signature verifies with `codesign --verify --deep --strict`; its bundled bridge exactly matches source. No production launch agent was loaded by the packaging step.
