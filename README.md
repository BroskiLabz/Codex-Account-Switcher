# Codex Automatic Account Switcher

Experimental macOS account manager that switches below a remaining-quota threshold. Account storage, browser sign-in, and usage tracking are derived from [liuzhao1225/codex-account-switcher](https://github.com/liuzhao1225/codex-account-switcher); attribution and the preserved MIT notice are in [UPSTREAM.md](UPSTREAM.md) and [LICENSE](LICENSE).

## Build and run

Requires macOS 14+, Swift 6.2+, `/usr/bin/python3` 3.9 or later, and an installed Codex Desktop with its bundled engine. Live handoff is restricted to the tested engine `0.174.0-alpha.17`; a different version fails setup before Desktop is restarted.

```sh
./scripts/package-local-app.sh
open ".build/$(uname -m)-apple-macosx/release/Codex Automatic Account Switcher.app"
```

The app appears in the menu bar. Local builds are ad-hoc signed, without an automatic update feed. They are not notarized public releases.

## First connection

1. Quit any other account switcher. In **Manage**, register the current account and add another account using browser sign-in.
2. In **Settings**, enable **Automatically switch accounts** or choose **Set up automatic switching…** once. Setup validates the installed application, engine, and Python interpreter, then saves a private launcher and a per-user macOS launch agent.
3. If the running Codex connection needs a restart, a native **Restart Codex** / **Later** prompt appears. Finish active tasks before approving. The app requests a normal quit and waits; it never force-quits Desktop. Choosing **Later** preserves the preference while automatic switching remains paused. An already connected bridge saves the persistent setup without restarting Codex.
4. Wait for **Connected**. This requires a supported, initialized local runtime belonging to the launched Desktop process, the same credential home, and the same person/workspace as the registered account. Opening an application alone does not mark the connection ready.

Choose **Choose Codex…** if automatic discovery cannot find a renamed or custom installation. **Remove automatic-switching setup…** removes the owned launch agent and launcher and restores the previous native launch override, with a graceful restart when Codex is running. It also works if Codex has been removed. Turning off **Automatically switch accounts** pauses switching while keeping setup installed.

After setup, quit and reopen Codex normally from Finder, the Dock, or Launch Services. No setup button or additional restart is needed: the switcher verifies the new process automatically. When Codex is closed, Settings shows **Setup saved. Open Codex normally to connect.** Keep the companion running for account monitoring and automatic handoffs; its **Launch at login** setting is separate from the persistent Codex integration.

The agent applies the single `CODEX_CLI_PATH` override to the macOS GUI launch environment at login. It refuses a foreign custom override; setup and removal also preserve changed files and overrides. Empty overrides are treated as unset. Early login window restoration can precede the agent; if that restored process is unconnected, quit and reopen Codex normally. Setup does not change model-provider configuration, force Desktop cloud hosts into local transport, edit shell profiles, or modify the Codex application bundle.

The saved automation preference and effective connection remain separate. A lost connection or unconfirmed runtime account suspends automation. Moving Codex requires choosing its new installation; an unsupported engine update opens the native engine without switching until support is verified. The private launcher does not depend on the companion app's original location.

If a handoff leaves the running account unconfirmed, finish any remaining work and use **Set up automatic switching…** to request **Restart Codex** again. Recovery may require every previous connected local engine to exit before a new connection can replace the abandoned transaction. Automation resumes only after the new connection verifies the account.

## Switching behavior

- The default threshold is **3% remaining**, configurable from 1–99%. Choose **5-hour** (the default) or **Weekly** above the threshold, independently of the menu-bar display. Decisions use the selected window's raw percentages: 2.9% triggers, exactly 3% does not.
- Fresh successful readings of the selected window are required for both the current account and a replacement. A replacement must meet the selected threshold and have no exhausted or invalid reported window. Failed or cached readings cannot choose an account.
- Existing model requests finish before handoff. The engine waits between requests while its account is selected and verified, then prepares a fresh request with the replacement account. Completed tools are not replayed and the engine is not restarted during a switch.
- No eligible account means the current account stays selected. This application cannot create additional quota.
- Credential or runtime uncertainty suspends switching. Recovery must confirm the account before automation resumes.

Profiles live under `~/Library/Application Support/Codex Automatic Account Switcher/` with private permissions. The active account's quota and reset operations use the shared active `CODEX_HOME` (normally `~/.codex`); inactive accounts use their saved profile homes. Synchronization preserves a newer saved credential and pauses on a conflict it cannot order safely. Successful selection updates the shared active Codex credential. Only one account manager should manage that credential at a time.

## Verification and limits

See [testing](docs/testing.md), [system design](docs/system-design.md), and [macOS builds](docs/platform-releases.md).

Automated checks use temporary profiles, synthetic credentials, and a loopback backend. They must not restart the user's active Desktop or change real accounts. Native-engine tests establish client behavior for the exercised paths; they do not establish live backend acceptance.

Real-account Desktop handoff, service refresh-token rotation, account-bound history/reasoning, advanced tools, remote environments, and long concurrent workloads require separate target validation. The bridge is an experimental integration, not an atomic engine-internal pause API or a guarantee that every Desktop task can migrate.
