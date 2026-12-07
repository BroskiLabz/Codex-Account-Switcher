# Learnings

- A mock same-turn new-chat success does not establish existing-chat resume, Desktop startup, cloud host behavior, token rotation, or live account portability.
- Do not rename a persisted chat's provider or rewrite its history to hide the incompatibility.
- Do not handle a cancelled/expired credential mutation as an ordinary recoverable read failure.
- Tests must exercise natural process exit with input still open; forcibly terminating the wrapper masks its shutdown bug.
- Do not use workspace ID alone as person identity.

- Recovered C1 timeout: on Darwin combining flock and lockf on one auth.lock descriptor can conflict with the process itself (EWOULDBLOCK). Use one shared flock protocol across Swift and Python; do not stack advisory-lock APIs.

- Independent integrated review reproduced recovery-state drift: a retained runtime actor can keep an old lease even after Desktop reconnects, while a separate health-check adapter incorrectly restores Ready. Recovery must reconcile the lease or prove old participants gone; health must not confirm an unresolved transaction.

- LIVE-B16: Actual Desktop initializes without the optional initialized notification. The bridge must recognize only a matching successful initialize reply with valid version metadata. Existing fixtures always sent the notification and hid a real readiness failure. Native notification-free regression reproduced and fixed it.

- LIVE-B17: The stdio wrapper changes the native child's immediate parent, invalidating CODEX_MCP_PARENT_PID. Matching native source and a three-way native transport probe confirmed that truthful parent re-advertisement restores the bound MCP path without changing socket ownership or weakening authorization.

- Exercise real OS command runners: mocked launchctl tests missed a post-exit Foundation waitUntilExit hang. Keep Process lifecycle off Swift task thread hops; drain output while running and bound timeout/cancellation cleanup. Cancellation-aware operations need awaited uncancelled ownership-checked rollback.

- A changed SwiftPM resource list can leave an obsolete file in incremental bundle output. Release packaging must regenerate the exact known resource bundle and inspect the mounted image, not infer contents from Package.swift. Ad-hoc signature verification and Gatekeeper trust are separate: strict signature can pass while spctl correctly rejects.

- A refresh-task completion helper may not be an idle barrier when completion spawns catch-up work. Collision tests should prove their blocked/future-checkpoint preconditions, bound event waits with state diagnostics, and await cancellation-safe gate drain before removing fixtures. Same-source successful CI does not prove why another run stalled.
