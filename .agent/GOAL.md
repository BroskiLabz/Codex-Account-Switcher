# Reliable macOS account switching

Repair every issue in the audit of baseline `973cf37`. Keep existing chats usable, provide a professional initial restart flow, switch below a configurable raw remaining-quota threshold (default 3%), and continue connected tasks without replaying tools or restarting the engine during a switch.

## Acceptance gates

1. Existing `openai` chats start, resume, and continue through the bridge without provider migration. Desktop cloud/remote routing remains intact.
2. Natural native-child exit, closed input, cancellation, and startup failure produce clean helper shutdown with no Python abort or orphan.
3. Account handoff has explicit participant identity, deadlines, cancellation, and confirmation; no expired or abandoned operation can commit or race rollback.
4. Refreshed credentials cannot be downgraded; different users in one workspace cannot overwrite one another; external login changes are reconciled; failed rollback marks runtime identity unknown and suspends automation.
5. Threshold decisions use unrounded percentages. Exactly 3% does not trigger; 2.9% does.
6. Initial setup discovers the installed application, preflights it, requests a graceful restart, and reports Ready only after verification. Saved preference and effective connection state are distinct.
7. Supported build/test/release commands pass from the extracted repository and do not target the upstream repository.
8. Independent review, full affected tests, native-engine regression experiments, release packaging, and installed-target checks are reported separately. No claim of universal bug freedom or real-backend acceptance from mock results.

Do not touch real credentials, restart the user's active Desktop, or trigger real usage exhaustion during automated tests. Use isolated profiles, loopback services, and temporary fixtures. A necessary manual target check must be recorded as outstanding, not silently marked passed.
