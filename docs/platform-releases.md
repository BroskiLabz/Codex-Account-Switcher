# macOS builds and releases

**Codex Automatic Account Switcher 0.3.0** is published by **BroskiLabz** for Apple Silicon Macs running macOS 14 or later. Downloads belong to [BroskiLabz/Codex-Account-Switcher](https://github.com/BroskiLabz/Codex-Account-Switcher/releases).

## Download and install

Open the downloaded DMG, drag **Codex Automatic Account Switcher.app** to **Applications**, eject the DMG, and open the installed app. The disk image contains the app and an Applications shortcut; no installer or background setup runs when mounting it. Initial Codex integration is a separate action in the app's Settings.

Before setup, verify `/usr/bin/python3 --version` reports **3.9 or later**. This exact interpreter is required. Install Apple's Command Line Tools with `xcode-select --install` if needed, or use a full Xcode installation, then verify the path again. Homebrew or python.org Python at a different path is insufficient. Codex Desktop must include the tested native engine **`0.174.0-alpha.17`**.

The release uses an **ad-hoc code signature** and is **not notarized**. Apple has not verified BroskiLabz through a Developer ID signature or checked this app through notarization. If macOS blocks the first launch, try opening the app once, then go to **System Settings → Privacy & Security → Open Anyway**, confirm the app, and choose **Open**. [Apple documents this per-app exception](https://support.apple.com/en-us/102445).

Quit the switcher before replacing its app during an update. The bundle identifier and Application Support location remain stable, preserving saved profiles and settings. No automatic update feed is configured.

## Build and package

Building requires Swift 6.2 or later. `./scripts/package-local-app.sh` builds the app and verifies its signature. It does not install or publish the app. Local builds use an ad-hoc signature by default; set `CODESIGN_IDENTITY` to use an installed Developer ID identity. Signing alone does not notarize an app.

`node scripts/validate-release-tag.mjs v0.3.0` checks the shared-core version and packaging default. `RELEASE_VERSION` can override the bundle version for an explicitly prepared release.

CI runs the supported Swift, bridge, release-configuration, and packaging checks. Existing native-engine checks need an installed compatible Codex executable and run separately from hosted CI. Test results, signature verification, and a successful DMG build do not establish live-account or first-launch acceptance; see [testing](testing.md).

The repository does not distribute the upstream Windows client or website. Required third-party notices remain in [UPSTREAM.md](../UPSTREAM.md) and the bundled [MIT license](../LICENSE).
