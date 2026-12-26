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
        VStack(alignment: .leading, spacing: 16) {
            if let problem = work.problem ?? sources.problem { ProblemText(text: problem) }
            if let all = sources.value {
                let rows = filter(all)
                toolbar(all, shown: rows.count)
                if rows.isEmpty {
                    Text(
                        all.isEmpty
                            ? "No sources yet. Your agent adds them with you during the set-up, or press “Add source”."
                            : "No source matches that search and filter."
                    ).note()
                    Spacer()
                } else {
                    table(rows.sorted(using: order))
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(24)
        .task { await sources.follow(store) { db in try store.sources(db) } }
        .onChange(of: sources.value) { filter.forget(whatIsNotIn: sources.value ?? []) }
        .sheet(isPresented: $isAdding) { SourceForm(store: store, source: nil) }
        .sheet(item: $editing) { SourceForm(store: store, source: $0) }
    }

    private func toolbar(_ all: [Source], shown: Int) -> some View {
        // In a small window it takes two rows.
        let isNarrow = width < 1050
        let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            HStack(spacing: 8) {
                counted(all, shown: shown)
                if isNarrow { buttons }
            }
            HStack(spacing: 8) {
                pickers(all)
                SearchField(text: $filter.search).frame(minWidth: 140, maxWidth: isNarrow ? .infinity : 280)
                if !isNarrow { buttons }
            }
        }
    }

    private func counted(_ all: [Source], shown: Int) -> some View {
        HStack(spacing: 8) {
            Text(shown == all.count ? count(all.count, "source") : "\(shown.formatted()) of \(count(all.count, "source"))").microLabel()
            Spacer(minLength: 8)
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Check all") { act { try $0.requestCheck() } }.buttonStyle(.scout).disabled(work.isBusy).fixedSize()
        Button("Add source") { isAdding = true }.buttonStyle(.scout).fixedSize()
    }

    private func pickers(_ all: [Source]) -> some View {
        HStack(spacing: 8) {
            ScoutPicker(
                "Type", $filter.kind,
                [
                    (nil, "All types"), (.company, "Companies (\(all.count { $0.kind == .company }.formatted()))"),
                    (.board, "Job boards (\(all.count { $0.kind == .board }.formatted()))"),
                ])
            ScoutPicker("Read by", $filter.readBy, choices(all.map(\.readBy), any: "Read by anyone") { $0 })
            ScoutPicker("Industry", $filter.industry, choices(all.compactMap(\.industry), any: "Any industry", name: Self.capital))
        }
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
                    Text(source.name).font(.mono(13, weight: .semibold)).foregroundStyle(RowColor(.ink)).lineLimit(1)
                    if let url = webLink(source.url) {
                        Link(source.shortURL, destination: url).font(.mono(11)).foregroundStyle(RowColor(.muted)).lineLimit(1).help(source.url)
                    }
                }
                .padding(.vertical, 4).opacity(source.enabled ? 1 : 0.5)
            }
            .width(min: 180, ideal: max(200, width - 1130))
            if width > 860 { TableColumn("Type", sortUsing: SourceOrder(.kind)) { cell($0.kindName, $0) }.width(min: 80, ideal: 90, max: 140) }
            if width > 1100 {
                TableColumn("Industry", sortUsing: SourceOrder(.industry)) { cell(Self.capital($0.industry ?? ""), $0) }.width(min: 80, ideal: 130, max: 220)
            }
            if width > 1000 { TableColumn("Read by", sortUsing: SourceOrder(.readBy)) { cell($0.readBy, $0) }.width(min: 90, ideal: 130, max: 220) }
            TableColumn("Last checked", sortUsing: SourceOrder(.checked)) { source in
                VStack(alignment: .leading, spacing: 2) {
                    cell(Self.state(source), source)
                    if let problem = source.lastError { Text(problem).font(.mono(11)).foregroundStyle(RowColor(.danger)).lineLimit(2).help(problem) }
                }
            }
            .width(min: 120, ideal: width > 1300 ? 240 : 185)
            TableColumn("Open matches", sortUsing: SourceOrder(.matches)) { source in
                cell(source.openJobs.formatted(), source).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 114, ideal: 114, max: 130)
            TableColumn("") { buttons($0) }.width(210)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: Source.ID.self) { ids in
            if let source = rows.first(where: { ids.contains($0.id) }) { menu(source) }
        } primaryAction: { ids in
            editing = rows.first { ids.contains($0.id) }
        }
    }

    private func cell(_ text: String, _ source: Source) -> some View {
        Text(text).font(.mono(12)).foregroundStyle(RowColor(.ink)).lineLimit(1).opacity(source.enabled ? 1 : 0.5)
    }

    private func buttons(_ source: Source) -> some View {
        HStack(spacing: 6) {
            Button("Check") { check(source) }.disabled(!source.enabled || source.checkRequested)
            Button(source.enabled ? "Pause" : "Turn on") { turn(source) }
            Button("Edit") { editing = source }
        }
        .buttonStyle(.small).disabled(work.isBusy)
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
        Question(source == nil ? "Add a source" : "Edit source") {
            ScoutField("Address of a job site or careers page", text: $url)
            ScoutField(source == nil ? "Name (optional)" : "Name", text: $name)
            LabeledPicker(
                "Type", $kind,
                (source == nil ? [(nil, "Work it out from the address")] : []) + [
                    (.company, "Company: its own jobs"), (.board, "Job board: jobs from many companies"),
                ])
            if source == nil {
                Text("Sites with a public feed are read automatically every few hours. Your scheduled find-jobs agent browses the rest.").note()
            } else {
                ScoutField("Industry (its jobs come up a little earlier)", text: $industry)
                LabeledPicker("Read by", $isForAgent, [(false, "Public feed, if it has one"), (true, "AI agent")])
            }
            if let problem = work.problem { ProblemText(text: problem) }
            buttons.disabled(work.isBusy)
            if isRemoving { Text("Jobs already found on this site stay.").note() }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(source == nil ? "Add source" : "Save") { save() }.buttonStyle(.scoutPrimary).keyboardShortcut(.defaultAction)
                .disabled(url.isEmpty)
            Button("Cancel") { dismiss() }.buttonStyle(.scout).keyboardShortcut(.cancelAction)
            Spacer()
            if let source {
                if isRemoving {
                    Button("Remove it") { finish { try $0.removeSource(source.id) } }.buttonStyle(.scoutDanger)
                    Button("Keep it") { isRemoving = false }.buttonStyle(.scout)
                } else {
                    Button("Remove") { isRemoving = true }.buttonStyle(.scout)
                }
            }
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
