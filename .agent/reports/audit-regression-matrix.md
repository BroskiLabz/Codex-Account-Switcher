# Audit regression matrix

| ID | Audited defect | Owner | Required acceptance evidence |
|---|---|---|---|
| B01 | Existing chat provider changed on resume | Runtime | Persist openai chat, reconnect through bridge, resume and complete native mock turn without provider rewrite |
| B02 | Python buffered-stdin abort | Runtime | Native child exits while parent stdin stays open; helper exits cleanly, no abort/orphan |
| B03 | Global FORCE_CLI changes cloud routing | App + Runtime | Flag absent/scoped; local bridge setup tested without overriding durable/remote transport |
| B04 | Client deadline shorter than server operations | Runtime | Slow RPC timeout/cancel tests; no abandoned operation mutates after rollback |
| B05 | Expired barrier still allows selection | Runtime | Expire during login/confirmation; stale generation cannot report commit or release unconfirmed requests |
| B06 | Newer saved auth downgraded | Core | Saved-new/global-old regression; canonical active refresh and synchronization conflicts tested |
| B07 | Same-workspace wrong-person refresh overwrite | Runtime + Core | Different stable users sharing workspace cannot mirror credentials |
| B08 | External login C overwritten after prepare | Core | Suspended prepare plus C login; no unconditional B write or stale rollback |
| B09 | Failed rollback falsely confirms A | Core | Partial B selection + failed A rollback; runtime unconfirmed and automation suspended |
| B10 | Fractional remaining quota rounded before decision | Core | 2.9 triggers at3; exactly3 does not; candidates below3 cannot round into eligibility |
| B11 | Participants rediscovered between phases | Runtime | Runtime joins/exits at every phase; no silent mixed-account success |
| B12 | Saved enabled preference displayed as connected | App + Core | Preference persists separately; disconnected/restarted runtime disables effective automation and displays accurate state |
| B13 | Brittle application discovery | App | Expected bundle ID outside fixed paths; unusable candidate fallback; invalid bundle rejected |
| B14 | Broken extracted release/tests/upstream URLs | App | Supported JS suite passes; missing upstream projects not referenced; no active upstream update target |
| B15 | Unprofessional setup/no health handshake | App | Restart/Later confirmation; graceful quit only; preflight/readiness/failure/recovery regression paths |

Local acceptance and actual Desktop/live-service acceptance are separate. No fabricated target PASS.
