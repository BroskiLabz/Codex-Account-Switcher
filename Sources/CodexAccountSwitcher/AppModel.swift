import SwitcherCore
import Combine
import Foundation
import ServiceManagement
import AppKit
import UserNotifications
import UniformTypeIdentifiers

enum LaunchAtLoginState: Equatable {
    case disabled
    case enabled
    case requiresApproval
    case unavailable

    init(status: SMAppService.Status) {
        switch status {
        case .notRegistered:
            self = .disabled
        case .enabled:
            self = .enabled
        case .requiresApproval:
            self = .requiresApproval
        case .notFound:
            self = .unavailable
        @unknown default:
            self = .unavailable
        }
    }

    var isOn: Bool {
        self == .enabled || self == .requiresApproval
    }
}

@MainActor
final class AppModel: AccountController, @MainActor ObservableObject {
    @Published private(set) var launchAtLoginState: LaunchAtLoginState = .disabled
    let desktopSetup: DesktopSetupCoordinator
    private var connectionMonitor: Task<Void, Never>?
    private var accountGeneration = 0

    init(store: AccountStore, codex: any AccountClient, switchService: any SwitchServicing,
         subscriptionClient: (any SubscriptionClient)? = nil, desktopSetup: DesktopSetupCoordinator? = nil) {
        self.desktopSetup = desktopSetup ?? DesktopSetupCoordinator(system: LiveDesktopSetupSystem()) { pid, profile in
            let status = try await LiveRuntimeConnection().command("status")
            return DesktopRuntimeReadiness.matches(status, desktopPID: pid, profile: profile,
                activeHome: await store.activeCodexHome())
        }
        super.init(store: store, codex: codex, switchService: switchService, subscriptionClient: subscriptionClient)
        onWillChange = { [weak self] in
            self?.accountGeneration += 1
            self?.objectWillChange.send()
        }
        self.desktopSetup.onChange = { [weak self] in
            guard let self else { return }
            self.objectWillChange.send()
            if !self.desktopSetup.state.isReady { self.setRuntimeIdentityConfirmed(false) }
        }
        refreshLaunchAtLoginStatus()
    }

    static func live() -> AppModel {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Codex Automatic Account Switcher", directoryHint: .isDirectory)
        let store = AccountStore(baseURL: base)
        let codex = CodexClient()
        return AppModel(
            store: store,
            codex: codex,
            switchService: SeamlessSwitchService(store: store, runtime: LiveRuntimeConnection()),
            subscriptionClient: LiveSubscriptionClient()
        )
    }

    private var currentProfile: AccountProfile? { accounts.first { $0.id == activeAccountID } }
    var connectionState: DesktopConnectionState { desktopSetup.state }
    var connectionReady: Bool { runtimeIdentityConfirmed && connectionState.isReady }
    var connectionStatusMessage: String {
        connectionState.isReady && !runtimeIdentityConfirmed
            ? "The Codex account needs verification. Automatic switching is paused."
            : connectionState.message
    }
    var automaticSwitchingEffective: Bool { settings.automaticSwitchingEnabled && connectionReady }

    func connectCodex(selectedApplication: URL? = nil) async {
        guard !isMutating, !isAddingAccount else { return }
        setRuntimeIdentityConfirmed(false)
        let checkedGeneration = accountGeneration
        await desktopSetup.connect(profile: currentProfile, selectedApplication: selectedApplication)
        guard accountGeneration == checkedGeneration, !isMutating, !isAddingAccount else { return }
        setRuntimeIdentityConfirmed(connectionState.isReady)
    }

    func chooseCodexApplication() async {
        let panel = NSOpenPanel()
        panel.title = "Choose Codex"
        panel.message = "Select the installed Codex application."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await connectCodex(selectedApplication: url)
    }

    func openCodexNormally() async {
        guard !isMutating, !isAddingAccount else { return }
        setRuntimeIdentityConfirmed(false)
        await desktopSetup.openNormally()
    }

    func startConnectionMonitoring() {
        guard connectionMonitor == nil else { return }
        connectionMonitor = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshConnection()
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
            }
        }
    }

    func refreshConnection() async {
        guard !isMutating, !isAddingAccount else { return }
        let checkedGeneration = accountGeneration
        await desktopSetup.refresh(profile: currentProfile)
        guard accountGeneration == checkedGeneration, !isMutating, !isAddingAccount else { return }
        setRuntimeIdentityConfirmed(connectionState.isReady)
    }

    func stopConnectionMonitoring() { connectionMonitor?.cancel(); connectionMonitor = nil }

    func chooseAutomaticSwitching(_ enabled: Bool) async {
        guard !isMutating, !isAddingAccount, !connectionState.isConnecting else { return }
        if enabled, !NSRunningApplication.runningApplications(withBundleIdentifier: "com.liuzhao.codex-account-switcher").isEmpty {
            reportError(CodexClientError.processLaunchFailed("Quit the other account switcher before enabling automatic switching."))
            return
        }
        await setAutomaticSwitchingEnabled(enabled)
        if enabled, !automaticSwitchingEffective { await connectCodex() }
    }

    func chooseLowUsageThreshold(_ threshold: Int?) async {
        do {
            if threshold != nil, settings.lowUsageThreshold == nil {
                guard Bundle.main.bundleIdentifier != nil else {
                    showNotificationError(key: "low_usage_app_bundle")
                    return
                }
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                guard granted else {
                    showNotificationError(key: "low_usage_permission")
                    return
                }
            }
            try await setLowUsageThreshold(threshold)
        } catch {
            reportError(error)
        }
    }

    func postLowUsageNotification(title: String, message: String) {
        Task {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = message
            do {
                try await UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                )
            } catch {
                reportError(error)
            }
        }
    }

    private func showNotificationError(key: String) {
        visibleError = OperationError(
            stage: nil,
            titleKey: "operation_failed",
            messageKey: key,
            message: text(key),
            underlyingDescription: nil
        )
    }

    var launchesAtLogin: Bool { launchAtLoginState.isOn }
    var launchAtLoginRequiresApproval: Bool { launchAtLoginState == .requiresApproval }
    var launchAtLoginUnavailable: Bool { launchAtLoginState == .unavailable }

    func refreshLaunchAtLoginStatus() {
        let next = LaunchAtLoginState(status: SMAppService.mainApp.status)
        if next != launchAtLoginState {
            launchAtLoginState = next
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            reportError(error)
        }
        refreshLaunchAtLoginStatus()
    }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    func revealResetExpiryLog() {
        if FileManager.default.fileExists(atPath: resetExpiryLogURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([resetExpiryLogURL])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([resetExpiryLogURL.deletingLastPathComponent()])
        }
    }
}
