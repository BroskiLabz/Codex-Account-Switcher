# Approved live Desktop test — startup findings and corrected build

Status: **CORRECTED HELPER RELOAD PENDING**. No real-account handoff has executed; the starting account remains selected.

## Executed live observations

- User approved a controlled Desktop restart and two-account handoff, followed by restoring the starting account.
- The old companion exited normally and the rebuilt companion is running. The old upstream manager stays closed to avoid competing credential writers.
- The user completed the initial Desktop restart. This existing chat continued afterward.
- Desktop logged local stdio and durable websocket connections as initialized/connected. No provider-renaming resume mismatch or cloud originator-filtering error occurred in the inspected launch logs. Visual cloud-history acceptance is still unverified.
- The actual helper reported initialized=false despite the running chat. Separately, Desktop's own app-tools MCP binding fell back and closed.

## Repaired live-only defects

**LIVE-B16:** Actual Desktop can send its next RPC after the initialize reply without the optional initialized notification. The bridge now recognizes only a matching valid initialize success reply; error/malformed replies cannot establish readiness. Native regression reproduced the failure before the fix and passes after it.

**LIVE-B17:** The wrapper changes the native child's immediate parent. Native Codex ignored inherited MCP bindings because CODEX_MCP_PARENT_PID still named the original host. The bridge now relays its truthful launcher PID only when inherited metadata belongs to its actual parent and contains valid bindings. Binding bytes, socket-owner PID/UID checks, and code-signing authorization are unchanged.

## Executed repair checks

- Combined Python suite: **45 passed**.
- Native notification-free initialize, persisted openai resume, same-turn synthetic A→B, single tool execution, unchanged native PID, ordinary unconnected reuse, clean shutdown, and workspace-label mismatch rejection: **PASS**.
- Independent native MCP probe: direct and repaired wrapper use **bound_transport**; stale-parent metadata uses **fallback_transport**; all native processes exit cleanly.
- Rebuilt app: ad-hoc signature verified; bundled helper matches corrected source.
- Existing 207-test Swift run remains the last full Swift verification; no Swift production source changed in these two follow-ups.

## Next permitted action

The running Desktop helper still contains the previous code. In the rebuilt switcher's Settings, use **Set up automatic switching… → Restart Codex** once more to load both fixes. Computer Use refuses access to Codex for safety reasons; no alternate GUI automation was used to bypass that restriction. Existing authorization for the controlled A→B→original test remains valid after reload.

The parent has prepared an ignored detached driver that calls the exact production handoff and credential services, requires explicit execution, checks runtime and account identity, and restores A after a completed B handoff. It was compiled and checked only with synthetic policy/config tests; it has **not** been executed against real accounts. It will not force recovery from unknown identity/lease state or overwrite an external account change.

Private restoration data lives only under ignored `.gravitas/sessions/live-desktop-test/checkpoint.json`; no real tokens or account identifiers appear in this public report. GUI/model/cloud acceptance must be reported separately from backend driver success.
