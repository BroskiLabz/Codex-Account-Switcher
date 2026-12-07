# Codex Automatic Account Switcher

<img src="assets/app-icon-1024.png" alt="Codex Automatic Account Switcher" width="160">

An experimental macOS menu-bar app by **BroskiLabz**. Register your Codex accounts, monitor their remaining quota, and switch below a chosen threshold while connected local tasks wait between requests.

## Install

Download the Apple Silicon DMG from [BroskiLabz releases](https://github.com/BroskiLabz/Codex-Account-Switcher/releases). It contains **Codex Automatic Account Switcher.app** and an **Applications** shortcut. Drag the app into Applications, eject the disk image, then open the installed app. It appears in the menu bar.

Requires **macOS 14 or later on Apple Silicon**, an installed Codex Desktop with the tested bundled engine **`0.174.0-alpha.17`**, and **`/usr/bin/python3` 3.9 or later**. The Python interpreter at that exact path is required; another Python installation does not replace it. Verify it in Terminal:

```sh
/usr/bin/python3 --version
```

If it is missing, install Apple's Command Line Tools with `xcode-select --install` and run the check again. A full Xcode installation also supplies the developer tools. Swift is needed only when building from source. A different Codex engine version fails setup before Codex is restarted.

This release is **ad-hoc signed and unnotarized**. Apple has not verified the publisher or checked this app through notarization. On first launch, macOS may block it. After trying to open it, use **System Settings → Privacy & Security → Open Anyway**, confirm the app name, then choose **Open**. See [Apple's instructions](https://support.apple.com/en-us/102445). Only approve an app downloaded from the release page you intended to use.

To update, quit the switcher and replace its app in Applications. Account profiles and settings stay in Application Support. There is no automatic updater.

## Build from source

Requires the runtime prerequisites above and Swift 6.2 or later.

```sh
./scripts/package-local-app.sh
open ".build/$(uname -m)-apple-macosx/release/Codex Automatic Account Switcher.app"
```

Local builds use the same ad-hoc signature by default. See [macOS builds and releases](docs/platform-releases.md) for packaging details.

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

## License and credits

Published by BroskiLabz under the [MIT License](LICENSE). Required third-party attribution and the original copyright notice are preserved in [UPSTREAM.md](UPSTREAM.md) and [LICENSE](LICENSE).
