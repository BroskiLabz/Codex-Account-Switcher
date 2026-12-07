# System design

The macOS menu-bar app uses `SwitcherCore` for private account profiles, browser sign-in, raw quota readings, credential synchronization, and switch transactions. The upstream extraction and preserved license are recorded in `UPSTREAM.md`.

## Desktop setup

`DesktopSetupCoordinator` separates a saved automation preference from effective connection readiness. Its states are restart required, waiting for Codex, connecting, ready, and failed. It discovers the expected Codex bundle through Launch Services or a validated user-selected application, checks the bundled engine and the exact Python interpreter used by the helper, and requests an initial graceful restart through a native confirmation. It never force-quits Desktop. Repeated setup returns immediately for an already configured and verified running process.

A completed application launch is insufficient. Readiness requires bridge protocol v2, a supported provider-preserving engine, initialized native process, Desktop process ancestry, the active credential home, and matching person/workspace identity. Missing or unknown identity pauses automation. A five-second health monitor revalidates the connection outside account mutations. A failed connection offers normal-launch recovery.

`DesktopIntegration` installs a private Python launcher, a copied bridge, an ownership receipt, and a per-user RunAtLoad launch agent. The agent conditionally applies one GUI launch-environment variable, `CODEX_CLI_PATH`, while refusing an unrelated override. New ordinary application launches inherit that value; `NSWorkspace.OpenConfiguration` supplies no special environment. The receipt preserves the original native override and hashes every generated file. Empty and absent values both restore as unset. Installation, repair, rollback, and removal compare ownership before changing files, jobs, or environment values. Symlinked, insecure, changed, and unknown installations fail closed.

The launcher sets `CODEX_SWITCHER_REAL_CLI` only inside its own process and runs the copied bridge with `runpy`, preserving the PID and native MCP parent bindings. It uses `/usr/bin/python3` explicitly. A different native engine version or missing/unreadable copied bridge executes the original native engine unchanged; account switching remains unavailable. Moving the native application requires explicit setup repair. Moving the companion does not break the installed copy. Cloud/remote host routing stays under Desktop's control; neither a custom provider nor forced local transport is installed.

Health checks require intact persistent configuration as well as runtime identity before reporting ready. Closing Codex leaves the setup saved, and a normal reopen is verified without another setup action. Removal does not require the native application to exist. The companion must run for automatic monitoring; its login preference is separate. RunAtLoad does not guarantee ordering before login-restored windows, so an early restored unconnected process may need one normal quit/reopen.

## Runtime boundary

`LiveRuntimeConnection` communicates with private local bridge sockets. The bridge preserves the native `openai` provider identity so persisted chats do not require provider migration. Model traffic uses a loopback proxy to wait at acknowledged native request boundaries while account selection changes. It must not replay completed tools or restart the native engine during handoff.

The [v2 contract](../scripts/fixtures/bridge-v2.schema.json) defines `status`, `prepare`, `select`, `complete`, and `cancel`. A lease fixes the transaction ID, participant runtime IDs/native PIDs, and deadline. A new engine waits while that transaction is active. `complete` follows the credential commit and native identity confirmation; `cancel` reconciles the running and saved account. An expired or uncertain selection stays held rather than releasing queued work under an unconfirmed account.

Runtime and saved-file identity remain separate state. A live socket or an unresolved transaction cannot establish switch readiness. Recovery must reconcile the participants or wait for every old engine to exit before a new connection replaces an abandoned lease. The app's setup flow requests a graceful Desktop restart and verifies the replacement connection before restoring automation.

## Quota and storage

Threshold decisions use fresh successful readings and unrounded remaining percentages in the selected five-hour (default) or weekly window, defaulting to 3%. A replacement must meet the selected window's threshold and have no exhausted or invalid reported window. Cached display values are not selection evidence.

Profiles are stored separately from the upstream app with private permissions. Active-account quota and reset operations use the canonical active Codex home; inactive accounts use their profile homes. Synchronization compares refresh timestamps and the last synchronized credential digest, preserving both copies when ordering is ambiguous. Credential installation compares the active bytes again under the cooperating writer and native auth locks. These locks are released before model-boundary waits or native account RPCs. The current active Codex credential is shared, so concurrent independent credential managers are unsupported.

## Validation bounds

Automated tests use temporary profiles and a mock loopback backend. Native-engine checks must include existing-chat resume, tool execution, handoff, and clean shutdown. They do not establish acceptance by the live backend or correctness for every Desktop tool, remote environment, and long concurrent workload. Report installed-target validation separately from local tests and packaging.
