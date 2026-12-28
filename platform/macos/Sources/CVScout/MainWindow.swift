import CVScoutCore
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        content.frame(minWidth: 960, maxWidth: .infinity, minHeight: 440, maxHeight: .infinity)
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .failed(let problem):
            Nothing("CV Scout Can’t Open", "exclamationmark.triangle", problem).textSelection(.enabled)
        case .ready(let store):
            NavigationSplitView(columnVisibility: sidebar) {
                List(selection: page) {
                    ForEach(Page.allCases) { Label($0.name, systemImage: $0.icon).tag($0).accessibilityIdentifier("page-\($0.rawValue)") }
                }
                .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 260)
            } detail: {
                PageView(page: model.page, store: store)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            UpdateBanner(updates: model.updates)
                            SetUpBanner(store: store)
                        }
                    }
                    // Without a least size of 0, the split view gets as tall as the page says that it needs, also when that's taller than
                    // the window. Text that wraps says so for the narrowest it can be, and the top of the sidebar then leaves the window.
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                    .navigationTitle(model.page.name)
            }
        }
    }

    private var sidebar: Binding<NavigationSplitViewVisibility> {
        Binding { model.isSidebarShown ? .all : .detailOnly } set: { model.isSidebarShown = $0 != .detailOnly }
    }

    /// A click beside the pages leaves the open one open.
    private var page: Binding<Page?> {
        Binding { model.page } set: { if let page = $0 { model.page = page } }
    }
}

private struct PageView: View {
    let page: Page
    let store: Store

    var body: some View {
        switch page {
        case .stats: StatsPage(store: store)
        case .sources: SourcesPage(store: store)
        case .jobs: JobsPage(store: store)
        case .applications: ApplicationsPage(store: store)
        case .aboutMe: AboutMePage(store: store)
        case .mcp: MCPPage(store: store)
        case .accounts: AccountsPage(store: store)
        }
    }
}

/// A message above the page, with what can be done about it.
struct TopBanner<Buttons: View>: View {
    let icon: String
    let text: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                buttons
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
        }
        .background(.bar)
    }
}

/// Shown until the user's documents are written, because nothing is searched before that.
private struct SetUpBanner: View {
    let store: Store
    @Environment(AppModel.self) private var model
    @State private var missing = Live<[PersonalDocument]>()

    var body: some View {
        // Not a Group, because a task on nothing at all never starts.
        VStack(spacing: 0) {
            if missing.value?.isEmpty == false, model.page != .aboutMe, model.page != .mcp {
                TopBanner(
                    icon: "hand.wave",
                    text: "Welcome! Before jobs can be found for you, your agent has to know about you. Connect it on the MCP page, then paste the set-up prompt. To bring over what you have from another CV Scout, import it in the settings."
                ) {
                    SettingsLink { Text("Open Settings…") }
                    Button("Open MCP") { model.page = .mcp }.buttonStyle(.borderedProminent)
                }
            }
        }
        .task { await missing.follow(store) { db in try store.missingDocuments(db) } }
    }
}
