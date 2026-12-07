# macOS release 0.3.0

Status: **PUBLISHED** as an experimental prerelease: [v0.3.0](https://github.com/BroskiLabz/Codex-Account-Switcher/releases/tag/v0.3.0). Public download and checksum verified; local and hosted checks passed.

Publisher: BroskiLabz. App: Codex Automatic Account Switcher. User authorizes free ad-hoc Apple Silicon DMG with Applications shortcut and own-repository public GitHub release, with new sketch-based logo. No paid signing/notarization. Required upstream MIT notice remains legal attribution.

## DAG and gates

REL-1 owns packaging/version, REL-2 owns artwork/product identity/docs, REL-Q independently audits release risks and both contributions. REL-I integrates, tests, packages and verifies the actual DMG. REL-P tags verified source and publishes exact verified assets, checking remote hashes after upload. Parent owns shared state and publication.

Baseline3647860 was clean and already pushed. Swift244 tests/23 suites, Python45 tests and prior native mock/live handoff evidence are historical baselines; final candidate checks will be recorded independently. No claim of universal bug freedom or clean-Mac acceptance from local mock results. Avoid real credential/account/environment changes and restarting active native Desktop.

GitHub repository access verified for BroskiLabz/Codex-Account-Switcher; no existing releases. Active GitHub account has ADMIN permission. No implementation or external release mutation yet.

## Branding decisions

The user confirmed publisher BroskiLabz, existing app name and version0.3.0. The first generated green terminal-card design was rejected. The user requires no green and the actual Codex symbol; the revised monochrome two-card/opposing-arrow design using the installed Codex app's knot symbol was approved. Artwork generation used built-in image_gen with the installed app icon and user sketch as references. The approved source is copied into the repository by the branding worker; the generated green candidate is not part of the product. OpenAI retains ownership of its knot/trademark; independent-publisher attribution must not claim it as BroskiLabz artwork. Primary brand guidance does not establish permission to use the mark as a product icon; no legal clearance is claimed.

## Runtime and script gates

Packaging worker ccf8e4e+b0e2061 integrated as0f2596b+e5a9b8b. Independent source review accepted. Versioned DMG output stages only app plus Applications symlink; app includes LICENSE and UPSTREAM. No credentials, store state or private reports are staged.

Bundled engine0.174.0-alpha.17 isolated synthetic loopback test passed: persisted built-in openai chat resume; notification-free initialization; file-only workspace change rejected; same-turn A→B handoff; tool executes exactly once with its result preserved; no native restart; clean closed-input shutdown; ordinary unconnected chat reuse. This is an actual native-engine test using synthetic accounts and mock backend, not a real-backend account operation.

Release classification: public experimental/prerelease0.3.0, reflecting pinned alpha-engine compatibility and unavailable fresh-Mac/Gatekeeper/login acceptance. User has authorized publication; no further publication approval inferred from a skill.

## Final integrated local checks

- REL-1B stale-resource regression integrated as `da6baa5`; minimal packager clears only its validated known SwiftPM bundle before rebuilding. Synthetic regression failed before and passes after; outside/cache sentinels preserved. Independent source review accepted.
- REL-2 artwork/docs/UI integrated as `bcc45a5`; exact approved master copied; obsolete resource PNG and unused white logo removed. Menu PDF uses exact attributed official knot vectors, outline cards and opposing arrows. App icon is neutral black/white; publisher/version footer uses the shared version constant. Original MIT notice preserved with BroskiLabz modification credit; OpenAI marks excluded from ownership grant.
- Supported Swift suite: 244 tests /23 suites passed in42.712s. Two existing optional skips (fish and opt-in installed CLI). Build/type checking passed, only duplicate toolchain rpath warnings.
- Python bridge45 tests passed in8.844s. Final Node release/packaging13 tests passed in27.688s. Shell syntax, release-tag validation, diff check passed. No new runtime logic or native version relaxation.
- `scripts/package-dmg.sh` actually built the final app/UDZO image; release build17.82s. `hdiutil verify` VALID, portable SHA-256 check OK. App is strictly ad-hoc signed; container unsigned, intentionally unnotarized.
- Mounted read-only image independently passes25 checks: app+Applications shortcut, exact nine-file app allowlist, no credentials/config/cache/private reports, old PNG absent, arm64 version0.3.0/minOS14 in plist/Mach-O,29 system-only linked libraries, source-matching bridge/PDF/icon/LICENSE/UPSTREAM and empty scoped key/JWT scan.
- Copy from mounted image preserves valid strict signature. An AppKit command-line asset check loads the copied bundle's vector menu PDF using the production resource lookup, applies template sizing, verifies bundle version/identity/bridge, and rejects stale PNG. It passes without launching a GUI or touching account state.
- Gatekeeper `spctl --assess --type execute` rejects the copy, as expected for the selected free ad-hoc/unnotarized route. This is disclosed in README and release installation steps; no security protection was disabled.

DMG SHA-256: `55d59080a3193b6f141640f71e5393ecad2b9fa33df698b7bc0f2c2e760ecdb5`. Filename: `Codex-Automatic-Account-Switcher-macos-arm64.dmg`; output `dist/0.3.0/`, ignored by Git.

## Target acceptance and remaining limits

Executed local image creation/mount/copy/integrity/signature/resource-loading checks: VERIFIED. Actual native engine with synthetic loopback backend: VERIFIED. Existing real Desktop handoff observation remains historical corroboration, not a fresh install test.

Fresh-Mac, macOS14 hardware, real downloaded/quarantined first-launch approval, production account handoff on this newly packaged build, and logout/login restoration: NOT PERFORMED. No real credentials, accounts, native Desktop process or launch environment changed by this release verification. No universal bug-free, trademark-permission or Apple-trust claim. OpenAI brand guidance retains ownership and restricts incorporation in own branding; user explicitly requested and approved the symbol, but public-use permission is not established here.

Source and artifact gates accepted by independent reviewer. Next: fast-forward main without rewriting history, run hosted CI on the final source, tag that verified source, draft/upload exact DMG+checksum, independently verify remote download bytes, then publish as experimental prerelease. No further permission required: publication was explicitly requested.

## Hosted-CI publication hold

Source/tag `eb041fc` was pushed to main and v0.3.0. Draft DMG and checksum uploaded; re-download matches local verified SHA-256 exactly. Tagged CI47763761333 passed all checks (244Swift/23suites, bridge/release tests and packaging). Duplicate main CI47763587975 stalled after the start of autoResetCheckpointCollidingWithBusyRefreshCatchesUpAndConsumesOnce for over8minutes, then was cancelled to obtain logs. It is not counted as a successful run.

Independent audit establishes unbounded fixture continuations as a liveness/diagnostic defect; the logs alone do not establish whether the underlying missed event is a controller or fixture race. Publication remains draft. REL-CI-F1 owns a test-only bounded diagnostic correction; REL-CI-Q1 independently reviews causal scope and results. No production change is authorized from conjecture. Earlier agents hit a usage limit before making edits; resumed agents continue from the clean test worktree.

## Bounded CI test correction

Worker `b7f4735` integrated as `5d9cb04`; only BackgroundPollingAndSettingsTests.swift changes. Fixture event/model waits now use bounded cancellation-aware checks and named state diagnostics. The collision explicitly proves its read is blocked before a future checkpoint. Timeout/cancellation regressions verify gate draining, zero active/blocked reads and fixture removal; cleanup is uncancelled and awaited. All original collision/consume-once assertions remain.

Independent final diff and logs accepted. Focused10tests passed3.380s; final committed collision8/8 repetitions passed2.317–2.335s with30s external watchdog, none triggered. Full supported Swift suite passed247tests/23suites in34.317s. This fixes test-harness liveness and diagnostics; the original hosted event trigger remains unproven and is not labelled runner-only.

`git diff v0.3.0 -- Sources Package.swift scripts assets README.md docs LICENSE UPSTREAM.md .github` is empty. The frozen release tag and verified uploaded app/DMG remain unchanged. The post-tag commit hardens tests only, so no artifact rebuild or tag rewrite is warranted. Main hosted confirmation is required before publication.

## Published release receipt

GitHub release v0.3.0 is public (`isDraft=false`, `isPrerelease=true`), published2026-12-07. URL: https://github.com/BroskiLabz/Codex-Account-Switcher/releases/tag/v0.3.0 . Uploaded assets are only the Apple Silicon DMG (2,554,555bytes) and its115byte portable checksum; GitHub adds source archives automatically. No Windows installer or update feed was uploaded. Annotated tag remains frozen at eb041fc; main includes test-only hardening and engineering evidence.

Updated hosted run47767824156 on main74f5cce passed every step: Swift247tests/23suites in34.748s, Python45tests in8.538s, Node13tests, package/signature/archive/upload checks. The prior stalled/cancelled run is disclosed in release notes; its exact trigger remains unproven. Successful tag CI47763761333 is retained as original source evidence.

Unauthenticated public download from the final v0.3.0 URL passed byte/hash comparison with the independently reviewed local DMG. Public checksum download passed shasum -c. Verified SHA-256: `55d59080a3193b6f141640f71e5393ecad2b9fa33df698b7bc0f2c2e760ecdb5`. No release assets changed after validation. Mounted test volume was ejected cleanly. Main working tree is being finalized with this documentation-only receipt; no further product or test changes.

Remaining limits are unchanged: free ad-hoc/unnotarized Gatekeeper approval, pinned native engine support, unperformed fresh-Mac/minimum-OS/login acceptance, no universal bug-free claim, and no OpenAI trademark permission determination. The release notes link the hosted checks and document requirements, installation and these limitations.
