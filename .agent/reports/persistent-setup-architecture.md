# Persistent setup architecture

Owner: PSET-A (Architect/Researcher). Date: 2026-12-07. Scope: read-only application/code discovery, isolated fixtures, and this report. Production implementation and final acceptance belong to the Principal and implementation owner.

## Decision

Use one per-user GUI-session environment override, `CODEX_CLI_PATH`, pointing to a stable private launcher in Application Support. A per-user `RunAtLoad` LaunchAgent invokes that launcher with `--apply-environment` at login. The same guarded apply operation runs during initial setup. Ordinary Codex launches then inherit the override through LaunchServices; they no longer depend on `NSWorkspace.OpenConfiguration.environment` from the companion.

The Principal finalized D016 with a generated Python launcher. It embeds the validated native executable path and sibling copied bridge path, sets `CODEX_SWITCHER_REAL_CLI` only in its own process, and runs the unchanged bridge with `runpy.run_path(..., run_name="__main__")`. This keeps one global key and the actual Desktop → Python helper parent relationship. No new bridge config file or runtime protocol is needed.

The apply operation accepts an empty effective value, this installation's launcher, or an explicitly accepted previous value equal to the validated native executable. It rejects an unrelated nonempty override. Initial install records the previous effective value; removal first unloads the agent, then restores that value only while the current key still equals our launcher. Blank and unset are canonicalized to unset because the installed Desktop trims the value and treats both as no override. No whole-environment dump is needed.

The private launcher must check the native version before enabling the bridge. Exact supported version plus a readable bridge enables switching. An unsupported native version or missing bridge copy executes the native CLI unchanged, with `CODEX_CLI_PATH` reset to the native executable. An absent/moved native executable needs repair and must produce an actionable error; it must not execute an arbitrary discovered command. Unsupported-version pass-through does not mark switching Ready.

## Why no Desktop preference

Inspected target: `/Applications/ChatGPT.app`, bundle `com.openai.codex`, application `26.1201.41126`, native `0.174.0-alpha.17`. Read the ASAR header and bounded JavaScript payloads without extraction into or modification of the bundle. SHA-256 of `Contents/Resources/app.asar`: `05840a4e07133d80d22cb1653841c1679c903090bd230d0f59f523f0be1541ce`.

The installed archive provides these concrete findings (offsets are character offsets in the corresponding UTF-8-decoded JavaScript payload):

| File inside ASAR | Offset / module | Finding |
| --- | --- | --- |
| `.vite/build/early-bootstrap-709-ab7c3b8a0317229d.js` | 9089 / module 75211 | Exports the literal local host `{id:"local",display_name:"Local",kind:"local"}`. |
| `.vite/build/early-bootstrap-916-3539fd2a37f1bebe.js` | 828113 | Imports module 75211 as `f4`. |
| Same file | 3772211 | `getHostConfigForHostId(e)` returns `f4.a` directly for `"local"`. |
| Same file | 3772912 | `createAppServerConnection(e,t=f4.a,...)` defaults to that local literal. |
| `.vite/build/app-server-host.js` | 430436 | Transport resolver accepts nonempty `hostConfig.codex_cli_command` first, then the environment override. |
| Same file | 428837–429436 | Local transport honors `CODEX_CLI_PATH`; this avoids only the local daemon optimization. It does not globally force cloud/durable websocket hosts into CLI mode. |

A whole-archive literal search of JavaScript payloads found consumers of `codex_cli_command`, remote host construction, and the local literal above. A bounded follow-up found no `--codex-cli`, `codexCliCommand`, `codex-cli-command`, `cli-path`, `hosts.json`, or `hosts.toml` persistence source. This is evidence that the inspected local-host construction has no discovered user override path, not a claim that every future Desktop build lacks one. `codex_cli_command` is a transport field, not an established localhost user preference. Public documentation search likewise did not establish a supported persistent localhost setting for it.

## Platform evidence

The installed `launchctl(1)` manual states that `setenv` changes the environment for future launchd processes in the caller's context, and `unsetenv` removes it for future processes. `getenv` returns the value launchd would supply. This is the relevant scope: all later GUI-session processes can see `CODEX_CLI_PATH`, not only Codex. The key holds an executable path, not a credential.

The installed `launchd.plist(5)` manual defines `EnvironmentVariables` as variables for the agent job itself, so placing `CODEX_CLI_PATH` only in that dictionary would not configure independently launched Codex. It defines `RunAtLoad` as one launch when the job loads; it does not establish ordering against app restoration at login.

Apple documents per-user agents under `~/Library/LaunchAgents` and their loading at GUI login in [Creating Launch Daemons and Agents](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html). Apple also describes user agents and `launchctl` management in [Script management with launchd in Terminal on Mac](https://support.apple.com/en-mide/guide/terminal/apdc6c1077b-5d5d-4d35-9c19-60f2397b2369/mac). These primary sources support login reapplication and normal service management; the installed manual and executed fixture establish this host's precise environment behavior.

`launchctl config user` is not an alternative general environment store: the installed manual deliberately limits persistent environment configuration there to `PATH`. Editing shell startup files would affect a different launch path. Neither is needed.

## Executed GUI persistence proof

The independent QA owner obtained approval for a random `SWITCHER_PERSISTENCE_TEST_*` key and a temporary private agent label. No real `CODEX_*` key was changed. See [persistent-setup-qa.md](persistent-setup-qa.md) for the durable test details.

| Control / test | Observation |
| --- | --- |
| Initial ordinary NSWorkspace baseline | PID 96478 saw no marker. |
| Explicit one-launch environment | Probe PID 96557 saw its marker. |
| Fresh ordinary NSWorkspace launch afterward | PID 96559 saw no marker. |
| Fresh `/usr/bin/open` launch afterward | PID 96607 saw no marker. |
| GUI-domain `RunAtLoad` agent applies marker | A fresh default NSWorkspace launch, PID 96643, inherited the marker. |
| Ordinary LaunchServices open after marker application | PID 96720 inherited the marker. |
| Ownership-checked unset and agent bootout | Final fresh PID 96729 saw no marker. |

All seven probe launches had different PIDs. This proves the difference between process-only setup and launchd-session persistence for ordinary new GUI launches on this host. The experiment used no actual Codex restart, account mutation, or credentials. It did not execute logout, reboot, Dock interaction, Finder interaction, or Spotlight interaction. `NSWorkspace` and `/usr/bin/open` exercised the relevant LaunchServices paths, but the report must not label that as an executed real Codex/Dock/Finder/Spotlight acceptance test.

QA also observed that absent `launchctl getenv` returns status 0 with zero output bytes here. Missing status must not depend on nonzero exit status. Blank/unset canonicalization avoids reading all other environment variables merely to distinguish these equivalent inputs.

QA subsequently ran a one-shot applying agent and checked its selected-job state was `not running`, its last exit code was 0, and no PID was present before ordinary `/usr/bin/open -n -W`. Fresh fixture PID 423 inherited the marker; baseline PID 323 and post-cleanup PID 434 saw none. Owned unset, agent bootout, and temporary-file cleanup passed. This explicitly proves ordinary LaunchServices inheritance survives exit of the applying process, without relying on the companion staying open. Actual Codex and logout/reboot remain unexecuted.

## Required change reach

The graph trace and source read show the shared setup seam is `DesktopSetupCoordinator` / `DesktopSetupSystem` / `LiveDesktopSetupSystem` in `Sources/CodexAccountSwitcher/DesktopSetup.swift`. `AppModel.connectCodex`, `openCodexNormally`, and its five-second `refreshConnection` call that seam. Readiness still requires matching Desktop PID, registered profile/person/workspace/home, and known runtime identity; installation status alone cannot establish Ready.

The implementation therefore reaches:

- Setup system installation, status inspection, guarded login apply, removal, and rollback after a partial install.
- Coordinator connect/refresh/recovery behavior, including no restart when ordinary reopen is already connected, no Ready from an old bridge after persistence was removed, and no destructive removal merely to open a normal copy.
- App status/menu/setup/recovery wording, keeping saved preference, installed integration, and effective runtime readiness distinct.
- Private copied launcher/helper, agent plist, and minimal ownership manifest. No exported runtime interface or bridge wire fixture needs changing.
- Setup mocks and focused regressions for install/remove/conflicts, supported/unsupported startup, copied helper paths, and PID/readiness races; packaging must retain any bundled installer resource used by the chosen implementation.
- User documentation for one-time setup, effective state, removal, session environment scope, update/move repair, and companion lifecycle.

Graph verification used project `Users-pernavjain-Documents-codex_account_switcher`, initial generation `2026-12-07T03:59:20Z`, with exact snippets and both-direction trace of the setup coordinator. Coverage reported no recorded issues for DesktopSetup, AppModel, DesktopSetupTests, and the actual bundled `Resources/codex_bridge.py` path. The graph auto-refreshed to `2026-12-07T04:13:16Z` during the reads. Reported unrelated AccountStore/CodexClient parse gaps were not used for structural absence claims. An initially guessed nonexistent `scripts/codex-switcher-bridge.py` path was corrected to the actual resource and read directly.

## Security and lifecycle requirements

Use user-owned private directories and files, reject symlinks or foreign ownership where installation/status/removal relies on ownership, use atomic writes, and never overwrite an unrelated existing agent or launcher. A manifest can record paths and the previous effective override, but contains no authentication material. Do not trust an arbitrary manifest native path without tying it to the discovered/preflighted Codex installation. Avoid shell interpolation; generated Python literals must preserve spaces, quotes, dollar signs, backticks, and newlines as data.

Keep the existing provider identity (`openai`), native authentication, cloud routing, and MCP binding checks. In particular, the launcher must not create a permanent intermediary parent process, spoof a broad ancestor PID, inherit all file descriptors, or relax the native peer PID/UID/code-signing checks. `runpy` executes the existing bridge in the launcher's process, preserving the immediate Desktop parent.

Removal unloads the agent before restoring the environment. It restores only if the currently effective value is still owned; a foreign value installed later is preserved. It does not delete shared Codex config or credentials. A missing launcher with a still-owned environment key is a repair/removal condition: deleting Application Support manually can leave a dangling executable override. The normal in-app uninstall must clear/restore the override before deleting its files.

The copied launcher/helper survive moving or removing the companion app bundle. A moved Codex bundle makes the embedded native path stale and requires setup repair; automatic arbitrary-path rediscovery is intentionally omitted. Updating Codex at the same native path reaches the version gate and starts native Codex without the bridge until the new build is verified. Verification must report whether that exact fallback was executed.

The environment and copied bridge remain available while the companion is closed. Quota-driven automatic switching still needs the companion's existing Swift selector/monitor running. The environment agent is not a new always-running quota selector. Existing companion launch-at-login behavior remains a separate preference.

## Limits and handoff

### Independent new-component review (PSET-R)

Reviewed only the implementation owner's new `DesktopIntegration.swift` for launcher/process/authorization behavior, native fallback, login environment ownership, and private path ownership. The independent QA owner covers coordinator/cancellation/cleanup behavior. No production source was edited by this reviewer.

Concrete findings sent during implementation were: the native version probe must require exit 0 as well as matching text; an existing unreadable bridge must take native pass-through; generated files, especially the agent outside the private support root, must reject foreign ownership and group/other writes. A subsequent source read confirmed these fixes. The launcher passes the original argument list to native fallback without adding provider or base-URL configuration. The normal bridge remains the existing reviewed resource; its MCP relay and authentication are unchanged.

Compiled the actual `DesktopIntegration.swift` with temporary minimal type stubs, then called its actual `launcherData` formatter. The injected launchctl closure aborts if called, so fixture generation cannot change a job or session environment. Embedded the installed bundled native engine and an unchanged private bridge copy, then supplied that exact generated launcher to the existing isolated native MCP probe:

| Executed mode | Result |
| --- | --- |
| Direct native engine | `bound_transport`, PASS, clean native exit |
| Generated launcher → runpy bridge → native engine | `bound_transport`, PASS, clean native exit |
| Generated launcher with stale inherited parent metadata | `fallback_transport`, PASS, clean native exit |

The tested component's SHA-256 was `c2fa74a6797d84537c01cce1dfc1c9754eec13989fdd17381eb8ad2c4c94c61e`. The generated production formatter output for that temporary path had SHA-256 `7a04858e1eccbda05d63e3cf8e998027c4e7275860dabe43326660fb410a45b4`. Temporary paths are intentionally not retained; all fixture files were removed.

A separate fake-bridge invocation of the same actual formatter output asserted the helper PID equals the launched process PID, PPID remains the caller PID, arguments with spaces/quotes/backticks/dollar signs survive exactly, inherited MCP binding bytes and parent PID are unchanged before the existing relay, and `CODEX_SWITCHER_REAL_CLI` is set only inside the launched process. All assertions passed. These executed checks establish that `runpy` introduces no intermediary process and preserves native socket binding selection; they do not establish real Desktop reopening or live account switching.

The Principal also identified a historical-baseline repair case: first install accepts an explicit native A override, repair selects native B, and uninstall must still restore exact A. The initial receipt validator equated the saved prior value with the current native path, making the repaired receipt self-invalid. This was reported for a small validator/regression fix; acceptance must include its final test result.

After login the LaunchAgent re-applies the environment, but there is no proven ordering guarantee if macOS restores Codex before this one-shot agent runs. Do not force a restart or call that first restored process connected; a later ordinary reopen gets the applied environment, and readiness must describe the running process honestly. Actual logout/reboot acceptance remains separate.

The implementation owner may proceed on D016 after the Principal's acceptance of the marker proof. Independent review must inspect the generated launcher, apply guard, partial-install rollback, ownership checks, disable/remove path, unsupported-version fallback, and preservation of native MCP authorization. Existing tests cannot substitute for a real Desktop restart or two-account live acceptance.

Skipped: no Codex bundle patch, signing change, injection, TLS interception, shell profile edit, extra global `CODEX_SWITCHER_REAL_CLI`, new runtime bridge config protocol, or native-path search framework.
Risk: session-wide override, first-login app-restoration ordering, stale native path after moving Codex, and manual deletion of the installed launcher require honest status/repair handling; no actual Codex reopen or logout/reboot was performed by this task.
