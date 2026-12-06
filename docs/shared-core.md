# Native app and shared core

`SwitcherCore` owns account persistence, quota tracking, credential synchronization, threshold decisions, and account handoff coordination. The SwiftUI macOS app owns settings, account management, Desktop discovery/restart, and connection readiness.

`SwitcherHost` and `SwitcherPlatform` remain as shared-core compatibility/test support. This repository does not include or distribute the upstream Windows client.
