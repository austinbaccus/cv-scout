import SwiftUI

@main
struct CVScoutApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("CV Scout", id: "main") {
            MainWindow().environment(delegate.model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1440, height: 900)
        .commands { MenuCommands(model: delegate.model) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        Fonts.register()
        model.open()
    }

    /// Closing the window keeps the app in the Dock, so the finder and agents can go on working.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { model.close() }
}

struct MenuCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // There is only one window, so nothing can be new.
        CommandGroup(replacing: .newItem) {}
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Task { await model.updates.lookNow() } }.disabled(model.updates.isInstalling)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { show(.settings) }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .sidebar) {
            Button(model.isSidebarShown ? "Hide Sidebar" : "Show Sidebar") { model.isSidebarShown.toggle() }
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
