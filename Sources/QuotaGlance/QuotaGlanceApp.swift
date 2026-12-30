import AppKit
import QuotaCore
import SwiftUI

@main
struct QuotaGlanceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.window)

        Window("QuotaGlance", id: "dashboard") {
            DashboardView()
                .environment(model)
                .frame(minWidth: 760, minHeight: 560)
        }
        .defaultSize(width: 920, height: 680)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView()
                .environment(model)
                .frame(width: 620, height: 520)
        }
    }
}

/// Clicking the Dock tile of an already-running app sends a reopen, not a launch.
///
/// AppKit's default response is to bring an existing window forward — and the dashboard window is
/// suppressed at launch, so there is none, and the click does nothing at all. The count is what a
/// live view watches to do the opening, since `openWindow` exists only in the SwiftUI environment.
@MainActor
@Observable
final class DockReopenRequests {
    static let shared = DockReopenRequests()
    private(set) var count = 0

    private init() {}

    func record() {
        count += 1
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // With a window already up, AppKit's own handling is the right one.
        if !flag {
            DockReopenRequests.shared.record()
        }
        return true
    }
}

private struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var handledLaunchArguments = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: model.menuBarSymbol)
            if let remaining = model.minimumRemainingPercent {
                Text("\(remaining)%")
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.menuBarAccessibilityLabel)
        // The label is the one view alive for the whole session, so it is what can act on a Dock
        // click. The panel's own Dashboard button is only mounted while the panel is open.
        .onChange(of: DockReopenRequests.shared.count) { _, _ in
            openWindow(id: "dashboard")
            NSApp.activate(ignoringOtherApps: true)
        }
        .task {
            await model.start()
            guard !handledLaunchArguments else { return }
            handledLaunchArguments = true
            if ProcessInfo.processInfo.arguments.contains("--show-dashboard") {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
