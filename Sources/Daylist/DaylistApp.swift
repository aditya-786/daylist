import AppKit
import SwiftUI

@main
struct DaylistApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var store = AppStore()

    var body: some Scene {
        Window("Daylist", id: "main") {
            MainView().environmentObject(store)
                .frame(minWidth: 860, minHeight: 620)
        }
        .defaultSize(width: 1120, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    store.selectedPage = .settings
                    openWindow(id: "main")
                    store.updates.check()
                }.disabled(store.previewMode)
            }
            CommandGroup(after: .newItem) {
                Button("Refresh tasks") { store.refresh() }.keyboardShortcut("r", modifiers: .command)
                    .disabled(!store.canStartFullRefresh || store.previewMode)
            }
        }

        MenuBarExtra {
            MenuPanel().environmentObject(store)
        } label: {
            DaylistMenuBarLabel(updates: store.updates, list: store.currentList.name,
                                openCount: store.activeTasks.count, refreshing: store.isRefreshing)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct DaylistMenuBarLabel: View {
    @ObservedObject var updates: AppUpdates
    let list: String
    let openCount: Int
    let refreshing: Bool

    private var symbol: String {
        if refreshing { return "arrow.triangle.2.circlepath" }
        return updates.availableUpdate == nil ? "checklist" : "arrow.down.circle"
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            if openCount > 0 { Text("\(openCount)") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daylist")
        .accessibilityValue("\(list), \(openCount) open" + (refreshing ? ", refreshing" : "")
                            + (updates.availableUpdate == nil ? "" : ", update available"))
        .help(updates.availableUpdate == nil ? "Show top priorities in \(list)" : "Daylist update available")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let window = sender.windows.first(where: { $0.title == "Daylist" }) {
            window.makeKeyAndOrderFront(nil)
            sender.activate(ignoringOtherApps: true)
        }
        return true
    }
}
