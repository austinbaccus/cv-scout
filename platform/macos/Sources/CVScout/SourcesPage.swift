import CVScoutCore
import SwiftUI

struct SourcesPage: View {
    let store: Store
    @State private var sources = Live<[Source]>()
    @State private var work = Action()
    @State private var filter = SourceFilter()
    @State private var order = [SourceOrder(.name)]
    @State private var selection: Source.ID?
    @State private var isAdding = false
    @State private var editing: Source?
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = work.problem ?? sources.problem { ProblemText(text: problem).padding(16) }
            if let all = sources.value {
                let rows = filter(all)
                if rows.isEmpty {
                    if all.isEmpty {
                        Nothing("No Sources", "globe", "Your agent adds them with you during the set-up. You can also add one with the + button.")
                    } else {
                        Nothing("No Results", "magnifyingglass", "No source matches that search and filter.")
                    }
                } else {
                    table(rows.sorted(using: order))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onSettledChange(of: { $0.size.width }) { width = $0 }
        .navigationSubtitle(sources.value.map(subtitle) ?? "")
        .search($filter.search)
        .toolbar {
            ToolbarItem { filterMenu(sources.value ?? []) }
            ToolbarItem {
                Button("Check All", systemImage: "arrow.clockwise") { checkAll() }.disabled(work.isBusy).help("Read all sources again")
            }
            ToolbarItem { Button("Add Source", systemImage: "plus") { isAdding = true }.help("Add a source") }
        }
        .focusedSceneValue(
            \.pageCommands,
            [
                PageCommand(name: "Add Source…", key: "n") { isAdding = true },
                PageCommand(name: "Check All Sources", key: "r", isEnabled: !work.isBusy) { checkAll() },
            ]
        )
        .task { await sources.follow(store) { db in try store.sources(db) } }
        .onChange(of: sources.value) { filter.forget(whatIsNotIn: sources.value ?? []) }
        .sheet(isPresented: $isAdding) { SourceForm(store: store, source: nil) }
        .sheet(item: $editing) { SourceForm(store: store, source: $0) }
    }

    private func subtitle(_ all: [Source]) -> String {
        let shown = filter(all).count
        return shown == all.count ? count(all.count, "source") : "\(shown.formatted()) of \(count(all.count, "source"))"
    }

    private func checkAll() { act { try $0.requestCheck() } }

    private func filterMenu(_ all: [Source]) -> some View {
        let isOn = filter.kind != nil || filter.readBy != nil || filter.industry != nil
        return Menu {
            Choices(
                "Type", $filter.kind,
                [
                    (nil, "All Types"), (.company, "Companies (\(all.count { $0.kind == .company }.formatted()))"),
                    (.board, "Job Boards (\(all.count { $0.kind == .board }.formatted()))"),
                ])
            Choices("Read By", $filter.readBy, choices(all.map(\.readBy), any: "Anyone") { $0 })
            Choices("Industry", $filter.industry, choices(all.compactMap(\.industry), any: "Any Industry", name: Self.capital))
            Divider()
            Button("Clear Filters") { (filter.kind, filter.readBy, filter.industry) = (nil, nil, nil) }.disabled(!isOn)
        } label: {
            Label("Filter", systemImage: isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .pickerStyle(.menu).help("Filter the sources")
    }

    private func choices(_ values: [String], any: String, name: (String) -> String) -> [(value: String?, name: String)] {
        let counts = Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +)
        return [(nil, any)] + counts.sorted { $0.key < $1.key }.map { ($0.key, "\(name($0.key)) (\($0.value.formatted()))") }
    }

    private static func capital(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    private func table(_ rows: [Source]) -> some View {
        Table(rows, selection: $selection, sortOrder: $order) {
            TableColumn("Site", sortUsing: SourceOrder(.name)) { source in
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.name).fontWeight(.medium).lineLimit(1)
                    if let url = webLink(source.url) {
                        Button(source.shortURL) { NSWorkspace.shared.open(url) }.buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).help(source.url)
                    }
                }
                .padding(.vertical, 3).opacity(source.enabled ? 1 : 0.5)
            }
            .width(min: 180, ideal: max(200, width - 950))
            if width > 860 { TableColumn("Type", sortUsing: SourceOrder(.kind)) { cell($0.kindName, $0) }.width(min: 80, ideal: 90, max: 140) }
            if width > 1100 {
                TableColumn("Industry", sortUsing: SourceOrder(.industry)) { cell(Self.capital($0.industry ?? ""), $0) }.width(min: 80, ideal: 130, max: 220)
            }
            if width > 1000 { TableColumn("Read By", sortUsing: SourceOrder(.readBy)) { cell($0.readBy, $0) }.width(min: 90, ideal: 130, max: 220) }
            TableColumn("Last Checked", sortUsing: SourceOrder(.checked)) { source in
                VStack(alignment: .leading, spacing: 2) {
                    cell(Self.state(source), source)
                    if let problem = source.lastError { Text(problem).font(.subheadline).foregroundStyle(RowColor(.red)).lineLimit(2).help(problem) }
                }
            }
            .width(min: 120, ideal: width > 1300 ? 240 : 185)
            TableColumn("Open Matches", sortUsing: SourceOrder(.matches)) { source in
                cell(source.openJobs.formatted(), source).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 114, ideal: 114, max: 130)
            TableColumn("") { more($0) }.width(30)
        }
        .contextMenu(forSelectionType: Source.ID.self) { ids in
            if let source = rows.first(where: { ids.contains($0.id) }) { menu(source) }
        } primaryAction: { ids in
            editing = rows.first { ids.contains($0.id) }
        }
        .anewForColumns(from: [860, 1000, 1100], at: width)
    }

    private func cell(_ text: String, _ source: Source) -> some View {
        Text(text).lineLimit(1).opacity(source.enabled ? 1 : 0.5)
    }

    /// The same menu as a right click on the row.
    private func more(_ source: Source) -> some View {
        Menu { menu(source) } label: { Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(work.isBusy)
            .help("More").accessibilityLabel("More for \(source.name)")
    }

    @ViewBuilder private func menu(_ source: Source) -> some View {
        Button("Check Now") { check(source) }.disabled(!source.enabled || source.checkRequested)
        Button(source.enabled ? "Pause" : "Turn On") { turn(source) }
        Button("Edit…") { editing = source }
        Divider()
        Button("Copy Address") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(source.url, forType: .string)
        }
    }

    private static func state(_ source: Source) -> String {
        if !source.enabled { return "Paused" }
        if source.awaitsFinder { return "Waiting for the finder" }
        if source.checkRequested { return "Waiting for an agent" }
        return source.lastCheckedAt.map(ago) ?? "Not yet"
    }

    private func check(_ source: Source) { act { try $0.requestCheck(source.id) } }

    private func turn(_ source: Source) { act { try $0.changeSource(source.id, .init(enabled: !source.enabled)) } }

    private func act<Result: Sendable>(_ change: @escaping @Sendable (Store) throws -> Result) {
        Task { _ = await work.run { [store] in try change(store) } }
    }
}

/// Adds a site, or changes one.
private struct SourceForm: View {
    let store: Store
    let source: Source?
    @Environment(\.dismiss) private var dismiss
    @State private var work = Action()
    @State private var url: String
    @State private var name: String
    @State private var kind: SourceKind?
    @State private var industry: String
    @State private var isForAgent: Bool
    @State private var isRemoving = false

    init(store: Store, source: Source?) {
        (self.store, self.source) = (store, source)
        _url = State(initialValue: source?.url ?? "")
        _name = State(initialValue: source?.name ?? "")
        _kind = State(initialValue: source?.kind)
        _industry = State(initialValue: source?.industry ?? "")
        _isForAgent = State(initialValue: source?.reader == .agent)
    }

    var body: some View {
        Dialog(source == nil ? "Add a Source" : "Edit Source", problem: work.problem) {
            Form {
                TextField("Address:", text: $url, prompt: Text("A job site or careers page"))
                TextField("Name:", text: $name, prompt: source == nil ? Text("Optional") : nil)
                Choices(
                    "Type:", $kind,
                    (source == nil ? [(nil, "Work it out from the address")] : []) + [
                        (.company, "Company: its own jobs"), (.board, "Job board: jobs from many companies"),
                    ])
                if source == nil {
                    Text("Sites with a public feed are read automatically every few hours. Your scheduled find-jobs agent browses the rest.").note()
                } else {
                    TextField("Industry:", text: $industry)
                    Text("Jobs in the industries you like come up a little earlier.").note()
                    Choices("Read by:", $isForAgent, [(false, "Public feed, if it has one"), (true, "AI agent")])
                }
            }
        } buttons: {
            if source != nil { Button("Remove…", role: .destructive) { isRemoving = true } }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(source == nil ? "Add Source" : "Save") { save() }.keyboardShortcut(.defaultAction).disabled(url.isEmpty)
        }
        .disabled(work.isBusy)
        .confirmationDialog("Remove this source?", isPresented: $isRemoving, presenting: source) { source in
            Button("Remove Source", role: .destructive) { finish { try $0.removeSource(source.id) } }
        } message: { _ in
            Text("Jobs already found on this site stay.")
        }
    }

    private func save() {
        guard let source else {
            finish { [url, name, kind] in try $0.addSource(url: url, name: name, kind: kind) }
            return
        }
        // Only when it changed, because the finder then looks for a feed again.
        let reader: SourceReader? = isForAgent == (source.reader == .agent) ? nil : isForAgent ? .agent : .detect
        let changes = Store.SourceChanges(name: name, url: url, industry: industry, kind: kind, reader: reader)
        finish { try $0.changeSource(source.id, changes) }
    }

    private func finish<Result: Sendable>(_ change: @escaping @Sendable (Store) throws -> Result) {
        Task { if await work.run({ [store] in try change(store) }) != nil { dismiss() } }
    }
}
