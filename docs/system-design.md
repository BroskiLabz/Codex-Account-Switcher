# System design

The native macOS UI and `SwitcherCore` retain the reference project's account registry, private per-account credential homes, browser sign-in, quota normalization, and cached usage display. `UPSTREAM.md` pins that extraction and its license.

`AutomaticSwitchPolicy` evaluates only successful readings from the current refresh. It compares remaining quota in each reported window with the persisted threshold, defaulting to 3%. `AccountController` schedules one switch after the refresh completes and limits repeated failed attempts. Automatic switching is opt-in.

## Live handoff

`LiveRuntimeConnection` talks to private Unix sockets owned by `codex_bridge.py`. Desktop launches that helper through `CODEX_CLI_PATH`; the helper starts the original bundled engine and transparently relays its JSON-RPC messages. Auxiliary CLI commands go directly to the original binary. Private control replies never reach Desktop.

The helper supplies a Responses-compatible HTTP provider on loopback, preserving the native engine's tools, permissions, and history. It forwards credentials only to the fixed HTTPS Codex backend, rejects browser origins, respects system/environment proxies, rejects redirects, and passes request/response bytes through without interpreting compressed model payloads.

During a switch, new turns are queued and new model requests receive a retryable 503 with `Retry-After: 3`. In-flight streams are allowed to finish. Every tracked turn must acknowledge the current barrier, all concurrent request rejections must be acknowledged, and no forwarded request or admitted turn may remain in flight. The helper uses a conservative portion of the acknowledged retry delay to update auth before another sampling attempt starts.

`SeamlessSwitchService` validates both profile identities, saves the outgoing credential, prepares all connected runtimes, selects the target through `account/login/start`, and verifies `getAuthStatus` against the target token. Only then does it install the selected active credential and commit the registry. Selection failures attempt rollback while the barrier remains active; requests are released on success or failure. The service has no Desktop termination dependency.

The externally managed auth refresh callback delegates OAuth refresh to an isolated official app-server using the selected saved profile. A callback superseded by another account selection is rejected. Credential material is kept out of control responses, command arguments, and helper logs.

## Bounds

Preparation times out after 45 seconds. An abandoned barrier expires after 90 seconds. Private control sockets live in a current-user-only directory. Automatic handoff is restricted to the explicitly tested engine version; there is no fallback that closes Desktop.

This is an experimental integration, not an engine-internal atomic handoff. See the README for the executed tests and the real-account, Desktop GUI, history/encryption, and advanced-tool checks that remain outstanding. Independent account managers writing the shared active credential concurrently are outside the supported setup.
