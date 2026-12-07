import SwitcherCore
import AppKit
import SwiftUI

/// Resolves directly to `SwiftUI.State` property wrapper rather than the SDK macro overload,
/// allowing builds under both Command Line Tools and full Xcode.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct SwitcherApp: App {
    @NSApplicationDelegateAdaptor(SwitcherAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopover(model: appDelegate.model)
        } label: {
            MenuBarStatusLabel(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
        .commands {
            QuitApplicationCommands(model: appDelegate.model)
        }
    }
}

private struct MenuBarStatusLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            MenuBarLogo()
            if model.settings.showsMenuBarPercentage,
               let remainingPercent = model.activeRemainingPercent {
                Text("\(remainingPercent)%")
                    .monospacedDigit()
            }
        }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(menuBarAccessibilityLabel)
    }

    private var menuBarAccessibilityLabel: String {
        guard model.settings.showsMenuBarPercentage,
              let remainingPercent = model.activeRemainingPercent
        else {
            return "Codex Automatic Account Switcher"
        }
        return "Codex Automatic Account Switcher, \(remainingPercent)%"
    }
}

private struct MenuBarLogo: View {
    private static let logicalSize = NSSize(width: 17.5, height: 17.5)

    private static let image: NSImage = {
        let resourceBundleName = "CodexAccountSwitcher_CodexAccountSwitcher.bundle"
        let resourceBundle = [Bundle.main.resourceURL, Bundle.main.bundleURL]
            .compactMap { $0 }
            .map { $0.appending(path: resourceBundleName) }
            .compactMap { Bundle(url: $0) }
            .first
        guard let url = resourceBundle?.url(
            forResource: "menu-bar-logo",
            withExtension: "pdf"
        ), let image = NSImage(contentsOf: url) else {
            preconditionFailure("Missing menu-bar-logo.pdf")
        }
        image.size = logicalSize
        image.isTemplate = true
        return image
    }()

    var body: some View {
        Image(nsImage: Self.image)
            .frame(width: 17.5, height: 17.5)
            .accessibilityHidden(true)
    }
}

private struct QuitApplicationCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .appTermination) {
            Button(model.text("quit")) {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}
