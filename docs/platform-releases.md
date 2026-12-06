# macOS builds and releases

This extraction supports the macOS menu-bar app. Upstream Windows, website, signing keys, feeds, and publication workflows are not included.

`./scripts/package-local-app.sh` builds the app and verifies its signature. Local builds use an ad-hoc signature. Set `CODESIGN_IDENTITY` to use an installed Developer ID identity. Packaging does not notarize, publish, or install the app, and no automatic update feed is configured.

`node scripts/validate-release-tag.mjs v0.2.3` checks the shared-core version and packaging default. `RELEASE_VERSION` can override the bundle version for an explicitly prepared release.

`.github/workflows/ci.yml` runs the supported Swift, bridge, release-configuration, and packaging checks. The workflow selects Xcode 26.2, initializes checkout with SHA-256 objects to match the remote, and archives the app with `ditto` to preserve permissions and symlinks. Its artifact is a local test build. A public release still requires an explicitly configured Developer ID/notarization and distribution process. Existing native-engine checks require an installed compatible Codex executable and are run separately from hosted CI.
