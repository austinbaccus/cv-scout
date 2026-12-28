import SwiftUI
import Updater

@main
struct CVScoutApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("CV Scout", id: "main") {
            MainWindow().environment(delegate.model)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 900)
        .commands { MenuCommands(model: delegate.model) }
        Settings {
            SettingsWindow().environment(delegate.model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        settleName()
        model.open()
        Stalls.watch()
    }

    /// If the name can't change, the app works as it is.
    private func settleName() {
        guard AppModel.otherCopy() == nil else { return }
        do {
            guard let moved = try Name.settle(Bundle.main.bundleURL, discard: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
            else { return }
            try Name.open(moved)
            exit(0)
        } catch {
            Log.write("The app can't take its new name", error)
        }
    }

    /// Closing the window keeps the app in the Dock, so the finder and agents can go on working.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { model.close() }
}

struct MenuCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.pageCommands) private var pageCommands

    var body: some Commands {
        // There is only one window, so nothing can be new but what the page can add.
        CommandGroup(replacing: .newItem) {
            ForEach(pageCommands ?? []) { command in
                Button(command.name, action: command.run).disabled(!command.isEnabled)
                    .keyboardShortcut(command.key.map { KeyboardShortcut($0) })
            }
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Task { await model.updates.lookNow() } }.disabled(model.updates.isInstalling)
        }
        CommandGroup(replacing: .sidebar) {
            Button(model.isSidebarShown ? "Hide Sidebar" : "Show Sidebar") { withAnimation { model.isSidebarShown.toggle() } }
                .keyboardShortcut("s", modifiers: [.command, .control])
        }
        CommandMenu("Go") {
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { n, page in
                Button(page.name) { show(page) }.keyboardShortcut(KeyEquivalent(Character("\(n + 1)")))
            }
            Divider()
            Button("Show Data Folder") { NSWorkspace.shared.open(DataFolder.url) }
        }
        CommandGroup(replacing: .help) {
            Button("CV Scout on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/austinbaccus/cv-scout")!) }
            Button("Show Log") { NSWorkspace.shared.activateFileViewerSelecting([Log.file]) }
        }
    }

    /// Also when the window was closed.
    private func show(_ page: Page) {
        model.page = page
        openWindow(id: "main")
    }
}
