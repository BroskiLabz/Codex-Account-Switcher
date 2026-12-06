# Decisions

- D001: Preserve audited baseline branch; integrate repairs into `fix/reliable-account-switching` only after evidence review.
- D002: Three isolated worker worktrees (runtime/core/app), at most three workers plus Principal. Reuse audit owners and context. Rotate into independent review after implementation.
- D003: Fix the observed architectural failures before claiming UI or runtime readiness. Do not widen the supported runtime allowlist without executed evidence.
- D004: No live Desktop restart or real-account mutation during autonomous regression tests. Target acceptance remains separate from local acceptance.
- D005: Shared state is Principal-owned; worker reports arrive via agent messaging and are consolidated here to avoid write conflicts.

- D006: Keep the Swift prepare/select/release interface. LiveRuntimeConnection becomes an actor owning a version-2 opaque lease, fixed participant set, and deadline. The Core owns RuntimeSwitchError.indeterminate and a runtimeIdentityConfirmed flag distinct from file identity; App owns effective connection UI state.
- D007: Active global CODEX_HOME is the canonical refresh home after commit; inactive profiles own their own homes. Never downgrade a divergent saved profile blindly. Preserve prior synchronization generation and fail closed on ambiguous conflicts.
