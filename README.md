# Codex Automatic Account Switcher

Experimental macOS account manager with automatic switching below a remaining-quota threshold. Account storage, browser sign-in, and weekly/5-hour usage tracking are extracted from [liuzhao1225/codex-account-switcher](https://github.com/liuzhao1225/codex-account-switcher); see [UPSTREAM.md](UPSTREAM.md) and [LICENSE](LICENSE).

## Behavior

- Threshold defaults to **3% remaining**, configurable from 1–99% in Settings. Exactly 3% does not trigger a switch.
- Checks both reported quota windows using fresh readings every 30 seconds. Cached or failed readings cannot select a replacement account.
- Selects the saved account with the highest remaining quota across its reported windows; ties follow the user's account ordering.
- Lets existing model requests finish, holds new requests using native retry notifications, and updates the connected engine through `account/login/start` with externally managed ChatGPT credentials.
- Verifies the running engine's token before committing the saved selection, then releases requests. The engine retains chat/turn IDs, history, and completed tool results.
- A preparation timeout releases the barrier without switching. A failed selection attempts to restore the original account before releasing requests. A 90-second watchdog releases an abandoned barrier.

Automatic switching starts **off** until a compatible runtime is connected. The macOS app never invokes the upstream close/reopen switch service.

## Build and connect

Requires macOS 14+, Swift 6.2+ for building, `/usr/bin/python3` (3.9+), and an installed Codex Desktop/ChatGPT desktop app with its bundled Codex executable.

```sh
./scripts/package-local-app.sh
```

Open the resulting `.build/arm64-apple-macosx/release/Codex Automatic Account Switcher.app`.

1. Quit the original account switcher so only one application manages the shared active credential.
2. Register the current account and add other accounts using the inherited browser sign-in flow.
3. For the initial connection only, finish existing work and quit Desktop yourself. In this app's Settings, choose **Launch connected Codex**. The launcher uses `CODEX_CLI_PATH` to place the bridge on Desktop's own stdio connection; it does not attach to an unrelated daemon.
4. Enable **Automatically switch accounts** and choose the threshold.

Subsequent switches use the running engine. Already-running Desktop instances cannot acquire this bridge retroactively; the app refuses to close them automatically. The launcher selection must be used again after fully quitting Desktop.

Profiles live separately from the reference app under `~/Library/Application Support/Codex Automatic Account Switcher/`, with private file permissions. Successful selection updates the shared active `CODEX_HOME/auth.json`. No global model-provider configuration is rewritten. The upstream update feed and reset-consumption controls are not enabled in this fork's UI.

## Verification

```sh
./scripts/run-tests.sh
/usr/bin/python3 -m unittest discover -s scripts/tests -p 'test_bridge.py' -v
/usr/bin/python3 scripts/test-runtime-handoff.py
```

`CODEX_TEST_BINARY` can select a particular bundled executable for the integration check. That check uses temporary profiles, synthetic credentials, and a loopback mock service; it never uses the user's real sign-in. It requests a switch during an in-flight model response and asserts that the same native turn completes using A then B, with one successful tool execution, its result preserved, no exposed private token response, and no runtime restart.

The retained Swift tests run serially because their subprocess fixtures have short deadlines. The Command Line Tools runner disables the SDK's unavailable Testing/Foundation cross-import overlay; the application itself does not need this workaround.

## Compatibility and remaining validation

Live handoff is currently enabled only for engine **`0.174.0-alpha.17`**, the version exercised here. Unknown versions are rejected before holding requests. The bridge uses HTTP streaming and an experimental auth interface, with a conservative window inside the engine's acknowledged `Retry-After` wait. It is not an atomic engine-internal pause API.

The native shell/tool flow is verified against a mock backend. Two real ChatGPT accounts in the Desktop GUI, refresh-token rotation against the live service, account-bound encrypted reasoning/history, advanced tools, remote environments, and long concurrent workloads still need validation. Do not treat this prototype as a guarantee that every Desktop task can migrate between accounts. If all running turns cannot acknowledge a boundary within 45 seconds, the switch is skipped rather than forcing a process restart. If no eligible replacement exists, the current account stays selected; this cannot create additional quota.
