# Decisions

- D001: Preserve audited baseline branch; integrate repairs into `fix/reliable-account-switching` only after evidence review.
- D002: Three isolated worker worktrees (runtime/core/app), at most three workers plus Principal. Reuse audit owners and context. Rotate into independent review after implementation.
- D003: Fix the observed architectural failures before claiming UI or runtime readiness. Do not widen the supported runtime allowlist without executed evidence.
- D004: No live Desktop restart or real-account mutation during autonomous regression tests. Target acceptance remains separate from local acceptance.
- D005: Shared state is Principal-owned; worker reports arrive via agent messaging and are consolidated here to avoid write conflicts.

- D006: Keep the Swift prepare/select/release interface. LiveRuntimeConnection becomes an actor owning a version-2 opaque lease, fixed participant set, and deadline. The Core owns RuntimeSwitchError.indeterminate and a runtimeIdentityConfirmed flag distinct from file identity; App owns effective connection UI state.
- D007: Active global CODEX_HOME is the canonical refresh home after commit; inactive profiles own their own homes. Never downgrade a divergent saved profile blindly. Preserve prior synchronization generation and fail closed on ambiguous conflicts.

- D008: Runtime experiment proved built-in `openai_base_url` routes native model requests without renaming the `openai` provider. `chatgpt_base_url` did not route these requests. Existing-chat persistence/resume remains a separate gate. Preserve default Desktop cloud routing.

- D009: Remove dormant Sparkle/update UI rather than retain an unused framework and upstream publishing surface. No replacement updater is added; preserve the app bundle during CI artifact upload.
- D010: Canonical credential synchronization uses a shared lock order and bounded compare-and-replace. Never hold a credential file lock across waiting for model request boundaries or native account RPCs.

- D011: Matching native source and executed native login prove two Codex locks: outer auth.lock and committed-storage auth.json.lock. Short credential CAS operations take .switcher-auth.lock, then auth.lock, then auth.json.lock. No lock is held while awaiting account RPC/network requests.

- D012: User explicitly approved one controlled real Desktop restart and two-account handoff in a harmless disposable chat, followed by restoring the starting account. This approval supersedes D004 for this test only. Private account names/IDs and restoration checkpoints stay under ignored `.gravitas/sessions/live-desktop-test`; public reports use A/B labels.

- D013: Relay only truthful immediate launcher PID through the Python bridge when inherited MCP parent metadata belongs to its actual parent and contains valid native bindings. Preserve the binding bytes and original socket-owner PID; keep native peer PID/UID and code-signing validation unchanged. Never use broad FD inheritance or disable socket authorization.

- D014: Automatic switching gets its own persisted five-hour/weekly quota selector, default five-hour, independent of menu-bar display settings. Use the selected raw quota for the trigger and candidate threshold/ranking; do not require the other window to meet the selected threshold. A replacement with an explicitly exhausted or invalid reported window is still unusable. Preserve the existing candidate >= selected threshold rule and exact-threshold no-trigger behavior. No live settings/account changes in feature tests.

- D015: One-time setup must persist across ordinary Codex relaunch, with explicit ownership and reversible removal. Prefer a verified Desktop-supported persisted override over global GUI environment configuration. Never modify or resign the Codex bundle, alter shell startup files, weaken signing/peer authorization, or claim persistence from only the setup launch environment. Existing live sessions will not be restarted during feature verification.

- D016: Use one owned GUI-session `CODEX_CLI_PATH` override plus a per-user RunAtLoad LaunchAgent. The agent invokes a guarded mode in the private generated Python launcher, refusing unknown foreign overrides instead of unconditional setenv. The launcher keeps `CODEX_SWITCHER_REAL_CLI` process-local and runs the unchanged private bridge in the same PID; unsupported native versions or a missing bridge copy delegate to the native executable without switching. Preserve native MCP peer authorization and cloud routing. Blank/unset CODEX_CLI_PATH are equivalent to Desktop because it trims the value; canonical removal unsets it. No whole-environment dumps. Login restored-app ordering is not guaranteed and must not be claimed tested.

- D017: When a compatible bridge is already verified on the current Desktop PID, installing persistence for future launches must not force another restart. Recheck the same PID and readiness after install. A changed PID or lost readiness must return to explicit graceful restart approval, and failed/cancelled install must not quit Desktop.

- CONNECT (2026-12-07): reuse a small standard-library background process runner for setup/preflight; preserve existing receipt/CAS and Ready checks. Repair partial owned setup in place. Keep local verification separate from installed-app acceptance; do not bypass unavailable desktop controls or restart the active Codex during this diagnosis.

- REL (2026-12-07): ship arm64/macOS14+ only, free ad-hoc app in unsigned UDZO DMG+Applications symlink, portable SHA-256; no Developer ID/notarization/Windows/update feed. User confirmed BroskiLabz/name/v0.3.0 and approved monochrome actual-symbol artwork. Retain legally required upstream MIT attribution and OpenAI ownership. Public release marked experimental/prerelease because fresh-Mac/Gatekeeper/login acceptance is not established.
