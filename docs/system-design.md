# System design

The macOS menu-bar app uses `SwitcherCore` for private account profiles, browser sign-in, raw quota readings, credential synchronization, and switch transactions. The upstream extraction and preserved license are recorded in `UPSTREAM.md`.

## Desktop setup

`DesktopSetupCoordinator` separates a saved automation preference from effective connection readiness. Its states are restart required, connecting, ready, and failed. It discovers the expected Codex bundle through Launch Services or a validated user-selected application, checks the bundled engine and the exact Python interpreter used by the helper, and requests a graceful restart through a native confirmation. It never force-quits Desktop.

A completed application launch is insufficient. Readiness requires bridge protocol v2, a supported provider-preserving engine, initialized native process, Desktop process ancestry, the active credential home, and matching person/workspace identity. Missing or unknown identity pauses automation. A five-second health monitor revalidates the connection outside account mutations. A failed connection offers normal-launch recovery.

The launcher supplies `CODEX_CLI_PATH` without globally forcing Desktop hosts into CLI transport. Cloud/remote host routing must remain under Desktop's own control. The helper launcher uses `/usr/bin/python3` explicitly rather than selecting an arbitrary interpreter from `PATH`.

## Runtime boundary

`LiveRuntimeConnection` communicates with private local bridge sockets. The bridge preserves the native `openai` provider identity so persisted chats do not require provider migration. Model traffic uses a loopback proxy to wait at acknowledged native request boundaries while account selection changes. It must not replay completed tools or restart the native engine during handoff.

Runtime transactions and status are defined by the runtime-owned bridge contract. Participants, deadlines, cancellation, selection confirmation, and recovery must be verified together; a live socket alone does not confirm an account. Runtime and saved-file identity remain separate state. Uncertainty suspends automatic switching until verified recovery.

## Quota and storage

Threshold decisions use fresh successful readings and unrounded remaining percentages, defaulting to 3%. A replacement must have sufficient quota across its reported windows. Cached display values are not selection evidence.

Profiles are stored separately from the upstream app with private permissions. The current active Codex credential is shared, so concurrent independent credential managers are unsupported. A safe transaction must preserve newer refreshed credentials and detect an external account change instead of overwriting it.

## Validation bounds

Automated tests use temporary profiles and a mock loopback backend. Native-engine checks must include existing-chat resume, tool execution, handoff, and clean shutdown. They do not establish acceptance by the live backend or correctness for every Desktop tool, remote environment, and long concurrent workload. Report installed-target validation separately from local tests and packaging.
