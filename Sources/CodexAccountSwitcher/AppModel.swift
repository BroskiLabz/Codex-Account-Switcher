import SwitcherCore
import Combine
import Foundation
import ServiceManagement
import AppKit
import UserNotifications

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
    var onSettledChange: (@MainActor () -> Void)?

    override init(store: AccountStore, codex: any AccountClient, switchService: any SwitchServicing,
                  subscriptionClient: (any SubscriptionClient)? = nil) {
        super.init(store: store, codex: codex, switchService: switchService, subscriptionClient: subscriptionClient)
        onWillChange = { [weak self] in self?.objectWillChange.send() }
        onChange = { [weak self] in self?.onSettledChange?() }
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

    func launchConnectedCodex() async {
        do {
            let applications = ["/Applications/Codex.app", "/Applications/ChatGPT.app"].map { URL(fileURLWithPath: $0) }
            guard let application = applications.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
                  let identifier = Bundle(url: application)?.bundleIdentifier else {
                throw CodexClientError.processLaunchFailed("Install Codex Desktop first.")
            }
            guard NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else {
                throw CodexClientError.processLaunchFailed("Finish current tasks and quit Codex once, then launch connected Codex. Subsequent account switches keep it open.")
            }
            let binaries = ["Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "Contents/Resources/codex"]
                .map { application.appending(path: $0) }
            guard let binary = binaries.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
                throw CodexClientError.executableNotFound
            }
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "Codex Automatic Account Switcher/bridge", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let launcher = support.appending(path: "codex")
            try Data(contentsOf: LiveRuntimeConnection.helper).write(to: launcher, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.environment = [
                "CODEX_CLI_PATH": launcher.path,
                "CODEX_SWITCHER_REAL_CLI": binary.path,
                "CODEX_APP_SERVER_FORCE_CLI": "1",
                "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/local/bin",
            ]
            _ = try await NSWorkspace.shared.openApplication(at: application, configuration: configuration)
        } catch { reportError(error) }
    }

    func chooseAutomaticSwitching(_ enabled: Bool) async {
        do {
            if enabled {
                guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.liuzhao.codex-account-switcher").isEmpty else {
                    throw CodexClientError.processLaunchFailed("Quit the other account switcher before enabling automatic switching.")
                }
                let status = try await LiveRuntimeConnection().command("status")
                guard case let .array(runtimes) = status, !runtimes.isEmpty,
                      runtimes.allSatisfy({ $0.objectValue?["initialized"]?.boolValue == true
                          && $0.objectValue?["canSwitch"]?.boolValue == true }) else {
                    throw CodexClientError.processLaunchFailed("Launch a connected, supported Codex runtime before enabling automatic switching.")
                }
            }
            await setAutomaticSwitchingEnabled(enabled)
        } catch { reportError(error) }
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
