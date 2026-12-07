# Architecture and current repair boundaries

SwiftUI menu-bar app -> AccountController -> AccountStore / quota subprocesses / SeamlessSwitchService -> LiveRuntimeConnection -> private local bridge control -> native Codex app-server.

The bridge currently proxies model HTTP and stdio. The audited provider-renaming strategy is invalid for existing chats. Runtime owner must prove a provider-preserving route before retaining any implementation. Global FORCE_CLI also changes cloud host routing and must be removed or narrowed.

Core credential files and runtime memory are separate state. A successful transaction must confirm both before declaring the account selected. Refresh synchronization must identify person plus workspace and track which bytes/generation have changed; filesystem location is not a freshness signal.

Current protocol `prepare / select / release` lacks transaction identity and cancellation semantics. Runtime owner proposes the smallest corrected contract; Principal arbitrates with Core/App consumers before integration.

Execution: runtime architecture experiment and core integrity work are critical paths. App/release cleanup runs independently; final app integration depends on runtime readiness contract and core indeterminate-state behavior.

- Setup and preflight commands share DesktopSetupCommand (in DesktopIntegration.swift): synchronous background Process lifecycle, nonblocking output drain, monotonic timeout, bounded child cleanup and cancellation. Installer rollback retains ownership guards and completes uncancelled.
