import SwitcherCore
import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var model: AppModel
    let onBack: () -> Void

    var body: some View {
        ScrollView {
        VStack(spacing: 0) {
            PopoverHeader(
                title: model.text("settings"),
                backTitle: model.text("back"),
                onBack: onBack
            )
            Divider()

            sectionLabel("settings_general")
            settingRow("launch_at_login") {
                settingSwitch("launch_at_login", isOn: Binding(
                    get: { model.launchesAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
            }
            if model.launchAtLoginRequiresApproval || model.launchAtLoginUnavailable {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.text(model.launchAtLoginRequiresApproval
                        ? "launch_at_login_requires_approval" : "launch_at_login_unavailable"))
                        .foregroundStyle(.orange)
                    if model.launchAtLoginRequiresApproval {
                        Button(model.text("open_system_settings")) { model.openLoginItemsSettings() }
                            .buttonStyle(.link)
                    }
                }
                .modifier(SettingsDetail())
            }
            rowDivider
            settingRow("show_menu_bar_percentage") {
                settingSwitch("show_menu_bar_percentage", isOn: Binding(
                    get: { model.settings.showsMenuBarPercentage },
                    set: { enabled in Task { await model.setShowsMenuBarPercentage(enabled) } }
                ))
            }
            rowDivider
            settingRow("status_bar_usage_window") {
                Picker(model.text("status_bar_usage_window"), selection: Binding(
                    get: { model.settings.statusBarUsageWindow },
                    set: { window in Task { await model.setStatusBarUsageWindow(window) } }
                )) {
                    Text(model.text("five_hour")).tag(StatusBarUsageWindow.fiveHour)
                    Text(model.text("weekly")).tag(StatusBarUsageWindow.weekly)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            rowDivider
            settingRow("show_five_hour_usage") {
                settingSwitch("show_five_hour_usage", isOn: Binding(
                    get: { model.settings.showsFiveHourUsage },
                    set: { enabled in Task { await model.setShowsFiveHourUsage(enabled) } }
                ))
            }
            rowDivider
            settingRow("popover_account_rows") {
                Picker(model.text("popover_account_rows"), selection: Binding(
                    get: { model.settings.popoverAccountRows },
                    set: { rows in Task { await model.setPopoverAccountRows(rows) } }
                )) {
                    ForEach(PopoverAccountRows.allCases, id: \.self) { rows in
                        Text(rows.rawValue.formatted()).tag(rows)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            rowDivider
            settingRow("language") {
                Picker(model.text("language"), selection: Binding(
                    get: { model.settings.language },
                    set: { language in Task { await model.setLanguage(language) } }
                )) {
                    Text(model.text("system_default")).tag(AppLanguage.system)
                    Text(model.text("english")).tag(AppLanguage.english)
                    Text(model.text("simplified_chinese")).tag(AppLanguage.simplifiedChinese)
                    Text(model.text("italian")).tag(AppLanguage.italian)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            sectionLabel("settings_automation")
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if model.connectionState.isConnecting { ProgressView().controlSize(.small) }
                    Image(systemName: model.connectionReady ? "checkmark.circle.fill" : "link")
                        .foregroundStyle(model.connectionReady ? .green : .secondary)
                    Text(model.connectionStatusMessage)
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !model.connectionReady {
                    Button(model.connectionState == .waitingForCodex ? "Open Codex" : "Set up automatic switching…") { Task { await model.connectCodex() } }
                        .buttonStyle(.bordered)
                        .disabled(model.connectionState.isConnecting || model.isMutating || model.isAddingAccount)
                    HStack {
                        Button("Choose Codex…") { Task { await model.chooseCodexApplication() } }
                    }
                    .buttonStyle(.link)
                    .disabled(model.connectionState.isConnecting || model.isMutating || model.isAddingAccount)
                }
                Button("Remove automatic-switching setup…") { Task { await model.openCodexNormally() } }
                    .buttonStyle(.link)
                    .disabled(model.connectionState.isConnecting || model.isMutating || model.isAddingAccount)
                Text("Set up once, then reopen Codex normally. Initial setup may request one restart; later account switches keep Codex open. Turning off automatic switching keeps the setup installed.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Automatically switch accounts", isOn: Binding(
                    get: { model.settings.automaticSwitchingEnabled },
                    set: { enabled in Task { await model.chooseAutomaticSwitching(enabled) } }
                ))
                .disabled(model.connectionState.isConnecting || model.isMutating || model.isAddingAccount)
                if model.settings.automaticSwitchingEnabled, !model.automaticSwitchingEffective {
                    Text("Automatic switching is paused until the Codex account connection is verified.")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("Quota window")
                    Spacer()
                    Picker("Automatic switching quota window", selection: Binding(
                        get: { model.settings.automaticSwitchUsageWindow },
                        set: { window in Task {
                            do { try await model.setAutomaticSwitchUsageWindow(window) }
                            catch { model.reportError(error) }
                        } }
                    )) {
                        Text("5-hour").tag(StatusBarUsageWindow.fiveHour)
                        Text("Weekly").tag(StatusBarUsageWindow.weekly)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .accessibilityLabel("Automatic switching quota window")
                }
                HStack {
                    Text("Switch below remaining")
                    Spacer()
                    Picker("Remaining quota threshold", selection: Binding(
                        get: { model.settings.automaticSwitchThreshold },
                        set: { value in Task {
                            do { try await model.setAutomaticSwitchThreshold(value) }
                            catch { model.reportError(error) }
                        } }
                    )) {
                        ForEach(1...99, id: \.self) { Text("\($0)%").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Text(model.automaticSwitchStatus ?? "Checks the selected \(model.settings.automaticSwitchUsageWindow == .fiveHour ? "5-hour" : "weekly") quota window. Connected tasks wait between requests while the account changes.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            rowDivider
            settingRow("low_usage_reminder") {
                Picker(model.text("low_usage_reminder"), selection: Binding(
                    get: { model.settings.lowUsageThreshold },
                    set: { threshold in Task { await model.chooseLowUsageThreshold(threshold) } }
                )) {
                    Text(model.text("low_usage_off")).tag(nil as Int?)
                    ForEach(AppSettings.lowUsageThresholdRange, id: \.self) { percent in
                        Text("\(percent)%").tag(Optional(percent))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

        }
        .padding(.bottom, 6)
        .font(.system(size: 13))
        .controlSize(.small)
        .onAppear { model.refreshLaunchAtLoginStatus() }
        }
        .frame(maxHeight: NSScreen.main.map { $0.visibleFrame.height * 0.8 } ?? 650)
    }

    private var rowDivider: some View {
        Divider().padding(.horizontal, 14)
    }

    private func sectionLabel(_ key: String) -> some View {
        Text(model.text(key))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 2)
    }

    private func settingRow<Control: View>(
        _ key: String, @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 12) {
            Text(model.text(key))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            control()
        }
        .modifier(SettingsRowLayout())
    }

    private func settingSwitch(_ key: String, isOn: Binding<Bool>) -> some View {
        Toggle(model.text(key), isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .fixedSize()
    }
}

private struct SettingsRowLayout: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
    }
}

private struct SettingsDetail: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 11))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
    }
}
