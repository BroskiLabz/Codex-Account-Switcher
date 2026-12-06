# Live app-tools investigation

Status: **root cause verified: inserted bridge invalidates immediate-parent MCP binding**. Read-only inspection of the current installed Desktop and repository launcher. No application restart, account operation, credentials/settings change, tool payload read, or external network research was performed.

## Verified evidence

- Installed `/Applications/ChatGPT.app` Desktop 26.1201.41126 launches the local CLI with three standard streams only: `app.asar/.vite/build/app-server-host.js`, byte offset 424168, has `stdio:["pipe","pipe","pipe"]`. The proposed lost extra descriptor is unsupported for this local launch path.
- That same bundle at byte offset 431627 supplies `CODEX_MCP_PARENT_PID=String(process.pid)` plus `CODEX_MCP_PARENT_BINDING` derived from Desktop bindings. The native child is not the immediate child of this host under the wrapper: host50369 → Python50386 → native50388, verified using process PID/PPID/command fields only.
- Desktop creates a named `.mcp` socket with binding `{plugin_id,server_name,id,path,pid}`. In `early-bootstrap-916-3539fd2a37f1bebe.js`, its authorization path uses the packaged native `authorizeSocketPeer(fd, dev, true)` check. The separate dynamic app-tools socket uses the browser-use peer authorizer.
- Current Desktop49912 main log has 10 `dynamic_app_tools_peer_rejected` events with reason `untrusted-code-signing-identity`; first event line61 at 17:48:49.367Z. Its two `Codex app tools pipe closed` events are at lines122/141 (17:48:53.950Z / 17:48:58.458Z). Host50369 main log has five pipe-closed events. No `local_plugin_mcp_peer_rejected`, `local_plugin_mcp_session_failed`, or peer-authorization-unavailable event was found in these two current main logs.
- Exact error text comes from installed `plugins/openai-bundled/plugins/codex-app-tools/server.mjs`: line34711 identifies `CODEX_APP_TOOLS_PIPE_PATH`, line34852 opens `net.createConnection(this.pipePath)`, and line34866 emits the close error. Thus the observed startup error runs through the fallback Node plugin and dynamic named socket. It is not evidence of a lost extra inherited descriptor.
- Repository `DesktopSetup.swift:231` launches the wrapper and real-CLI variables. `codex_bridge.py:724` copies the environment and replaces only `CODEX_CLI_PATH` with the real path before Popen; `main` passes non-app-server calls directly to the real executable. It retains Desktop parent binding metadata while inserting a new process.

## Verified native root cause and minimal repair

The local source checkout is exactly tag `rust-v0.174.0-alpha.17`, matching the installed native engine. Its `codex-rs/codex-mcp/src/parent_socket.rs:32-40` documents and implements the immediate-parent requirement: it accepts `CODEX_MCP_PARENT_BINDING` only when parsed `CODEX_MCP_PARENT_PID` equals `std::os::unix::process::parent_id()`. Desktop supplies host50369; actual native parent is bridge50386. Consequently the direct native MCP binding is discarded. The fallback Node plugin then connects to the dynamic app-tools socket and the verified signing rejection closes it.

The separate `codex-rs/rmcp-client/src/parent_socket.rs:39-48` authenticates the socket peer PID against the original binding object's `pid`, and its UID against the current UID. Thus launcher parent PID and socket-owner PID serve different purposes.

Minimal legitimate repair for the app-server wrapper: relay bindings only when the inherited advertised PID equals the wrapper's actual parent, then set the native child's `CODEX_MCP_PARENT_PID` to the wrapper's actual PID. Preserve original binding JSON and socket-owner PID; leave invalid/untrusted inherited metadata unaccepted. No peer authorizer change, signing bypass, or broad inherited-descriptor option is needed.

Smallest verification: synthetic parent relay cases plus an isolated native direct-versus-bridged startup with a local MCP socket and metadata-only initialize receipt. The installed Desktop must eventually be relaunched through the repaired launcher to establish live-tool availability. Existing running native engines keep their startup bindings; an initialization-flag patch alone cannot restore this startup binding. No product source fix or live action was performed by this reviewer.

## Coverage and independent patch review

Codebase-memory Tier2 graph generation 2026-12-06T17:46:45Z located and traced run_bridge/main. Exact-path coverage for DesktopSetup.swift and codex_bridge.py was clean best effort; exact snippets were read. Installed app bundle, plugin script, process metadata, and logs were direct-read evidence outside the repository index. Matching native files were absent from the sparse/indexed source scope; their complete Git blob contents were read directly at the verified tag. A broad Git grep was stopped after causing partial-clone blob fetching; exact relevant files only were then read.

LIVE-B16 independent review **PASS**, commit `a5bfa216ed29b6fa58dabb45a5207d9173e30f088463bf88c5c99de424bf3cc3`. No blocking finding. Reviewed the complete three-file diff plus surrounding bridge initialization/forwarding, status, and prepare logic. Readiness requires a matched success reply with a usable runtime user-agent; error/malformed/method-bearing replies do not establish it, the consumed ID cannot be reused, and optional notification forwarding remains intact. Runtime allowlist and confirmed-account gates remain enforced. The native regression script has no remaining caller of the removed notify method.

Executed independently: `/usr/bin/python3 -m unittest scripts.tests.test_bridge.InitializationTests -v` in runtime worker worktree: **5/5 passed**. Worker reports 43 Python cases and installed-native synthetic handoff passed; those full runs were not repeated here. Exact changed source was read directly; refreshed main-project coverage generation 2026-12-06T17:56:33Z has no recorded gaps for the three affected files.

The separate initialization-flag patch does not repair startup MCP parent binding metadata. Live Desktop app-tools acceptance remains pending a repaired launcher and controlled restart.


## LIVE-B17 independent review

Review **PASS**, commit `10f8ded0d8be51694590b1009f86d1ce2b7c8192afdb8deedf95c0bf55ffd1d4` (subsequently integrated by the Principal). No blocking findings. The 15-line production delta only relays immediate-launcher PID inside `run_bridge`; direct `execve` passthrough remains unchanged. It requires the inherited ASCII-decimal PID to equal the wrapper's actual parent, native-compatible JSON with at least one structurally valid entry, an absolute socket path, and a positive signed-32-bit socket owner PID. Invalid siblings are ignored consistently with native `filter_map`; the original binding JSON bytes, including the socket-owner PID, are preserved. Stale/malformed metadata is not upgraded. Native UID/socket-owner verification and Desktop peer authorization are unchanged.

Executed independently: the two new ProcessLifecycleTests relay cases **2/2 passed** in the worker checkout. Exact changed source and tests were read; refreshed exact-path coverage generation 2026-12-06T18:09:53Z reported no recorded issue for bridge.py/test_bridge.py. No full Swift, Python, Rust build, or broad native handoff suite was repeated by this reviewer.

## Native MCP transport-selection regression

Saved reproducible self-check: `native-mcp-binding-probe.py` beside this report. It discovers an installed Desktop (or accepts `--application`), uses the repository helper by default (or `--helper`), creates a temporary credential-free CODEX_HOME with a synthetic plugin, and serves a private Unix socket from the installed bundled MCP SDK. The plugin's fallback stdio server advertises `fallback_transport`; the socket advertises `bound_transport`. `mcpServerStatus/list` must report the expected plugin/server identity, precisely one expected marker tool, no toolsError, and the corresponding serverInfo. Each native process must exit zero. Socket-owner PID and launcher PID are intentionally distinct, exercising their independent native checks.

Command from repository root:

```sh
/usr/bin/python3 .agent/reports/native-mcp-binding-probe.py
```

Observed output against integrated repaired helper and installed native `0.174.0-alpha.17`:

```jsonl
{"runtime": "codex-cli 0.174.0-alpha.17", "mode": "direct", "transport": "bound_transport", "result": "PASS", "cleanNativeExit": true}
{"runtime": "codex-cli 0.174.0-alpha.17", "mode": "wrapped", "transport": "bound_transport", "result": "PASS", "cleanNativeExit": true}
{"runtime": "codex-cli 0.174.0-alpha.17", "mode": "stale-parent", "transport": "fallback_transport", "result": "PASS", "cleanNativeExit": true}
```

A preceding independent temporary probe also executed the pre-B17 helper from `a5bfa216`: it advertised only `fallback_transport`, while the repaired helper advertised only `bound_transport`. The saved self-check requires no Git history: its stale-parent negative control establishes that untrusted metadata still falls back. Initial handwritten MCP discovery responses were rejected; the final fixture uses the installed SDK's exact protocol framing, and only that successful fixture is counted.

No actual Desktop binding, API key, auth file, remote model call, system-app mutation, or live restart was used. The target Desktop still needs a controlled restart to load both repairs; actual restored app-tools availability and the real A→B account handoff remain parent-owned acceptance gates.
