import CVScoutCore
import SwiftUI

struct MainWindow: View {
    /// How tall the bar at the top is that the window buttons sit in.
    static let bar: CGFloat = 28

    @Environment(AppModel.self) private var model
    @State private var isFullScreen = false

    var body: some View {
        content
            .frame(minWidth: 960, maxWidth: .infinity, minHeight: 500, maxHeight: .infinity)
            .background(Color.page)
            .foregroundStyle(Color.ink)
            .font(.mono())
            .tint(.brand)
            .ignoresSafeArea()
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in isFullScreen = true }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in isFullScreen = false }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .failed(let problem):
            Text(problem).lineSpacing(5).frame(maxWidth: 540).textSelection(.enabled)
        case .ready(let store):
            HStack(spacing: 0) {
                if model.isSidebarShown {
                    Sidebar()
                    Rectangle().fill(Color.hairline).frame(width: 1)
                }
                VStack(spacing: 0) {
                    UpdateBanner(updates: model.updates)
                    SetUpBanner(store: store)
                    PageView(page: model.page, store: store)
                        // A page that doesn't fit is cut off on the right, and doesn't push the sidebar out of the window.
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
                }
                .padding(.top, Self.bar)
            }
            .overlay(alignment: .topLeading) {
                // Right of the window buttons, which full screen doesn't have.
                SidebarButton().padding(.leading, isFullScreen ? 12 : 82).frame(height: Self.bar)
            }
        }
    }
}

private struct PageView: View {
    let page: Page
    let store: Store

    var body: some View {
        switch page {
        case .stats: StatsPage(store: store)
        case .settings: SettingsPage(store: store)
        case .sources: SourcesPage(store: store)
        case .jobs: JobsPage(store: store)
        case .applications: ApplicationsPage(store: store)
        case .aboutMe: AboutMePage(store: store)
        case .mcp: MCPPage(store: store)
        }
    }
}

private struct SidebarButton: View {
    @Environment(AppModel.self) private var model
    @State private var isHovered = false

    var body: some View {
        Button {
            model.isSidebarShown.toggle()
        } label: {
            Image(systemName: "sidebar.left").font(.system(size: 14)).foregroundStyle(isHovered ? Color.ink : .muted)
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(model.isSidebarShown ? "Hide the sidebar" : "Show the sidebar")
        .accessibilityLabel(model.isSidebarShown ? "Hide the sidebar" : "Show the sidebar")
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Mark().frame(width: 28, height: 28)
                Heading("CV SCOUT")
            }
            .padding(.horizontal, 8).padding(.top, 14)
            VStack(spacing: 4) { ForEach(Page.allCases) { SidebarItem(page: $0) } }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.top, MainWindow.bar).padding(.bottom, 16)
        .frame(width: 208)
    }
}

private struct SidebarItem: View {
    let page: Page
    @Environment(AppModel.self) private var model
    @State private var isHovered = false

    var body: some View {
        let isCurrent = model.page == page
        let shape = RoundedRectangle(cornerRadius: 6)
        Button {
            model.page = page
        } label: {
            Text(page.name).font(.mono(12)).tracking(0.96).textCase(.uppercase)
                .foregroundStyle(isCurrent ? Color.primaryInk : isHovered ? .ink : .muted)
                .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
                .background(isCurrent ? Color.primaryFill : isHovered ? .rowHover : .clear, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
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
                HStack(spacing: 8) {
                    Text("Welcome! Before jobs can be found for you, your agent has to know about you. Connect it on the MCP page, then paste the set-up prompt. To bring over what you have from another CV Scout, import it in the settings.")
                        .note()
                    Spacer(minLength: 0)
                    Button("Open MCP") { model.page = .mcp }.buttonStyle(.scout)
                    if model.page != .settings { Button("Open settings") { model.page = .settings }.buttonStyle(.scout) }
                }
                .padding(12)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.hairline))
                .padding(.horizontal, 24).padding(.top, 12)
            }
        }
        .task { await missing.follow(store) { db in try store.missingDocuments(db) } }
    }
}
