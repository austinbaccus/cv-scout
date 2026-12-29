import CVScoutCore
import SwiftUI

struct ApplicationsPage: View {
    private enum Shown: Hashable { case toSend, active, decided, all }

    private struct Everything: Sendable, Equatable {
        let applications: [Application]
        let drafts: [Draft]
    }

    let store: Store
    @State private var live = Live<Everything>()
    @State private var work = Action()
    @State private var picked: Shown?
    @State private var search = ""
    @State private var selection: Application.ID?
    @State private var order = [KeyPathComparator(\Application.appliedAt, order: .reverse)]
    @State private var opened: Application?
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = work.problem ?? live.problem { ProblemText(text: problem).padding(16) }
            if let all = live.value {
                if shown(all) == .toSend {
                    ToSend(store: store, width: width, drafts: all.drafts.filter { $0.matches(search) }, isSearching: isSearching)
                } else {
                    let current = shown(all)
                    list(all.applications.filter { (current == .all || $0.outcome.isActive == (current == .active)) && $0.matches(search) }, current)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onSettledChange(of: { $0.size.width }) { width = $0 }
        .search($search)
        .toolbar { if let all = live.value { ToolbarItem(placement: .principal) { lists(all) } } }
        .task {
            await live.follow(store) { db in Everything(applications: try store.applications(db, .all), drafts: try store.drafts(db)) }
        }
        // Once it's open, it stays where it is when the last one was approved.
        .onChange(of: live.value == nil) { if picked == nil, let all = live.value { picked = shown(all) } }
        .sheet(item: $opened) { ApplicationDetails(store: store, application: $0) }
    }

    /// Opens on what is waiting for the user, if anything is.
    private func shown(_ all: Everything) -> Shown { picked ?? (all.drafts.contains { $0.progress?.isYours == true } ? .toSend : .active) }

    private func lists(_ all: Everything) -> some View {
        let active = all.applications.count { $0.outcome.isActive }
        return Choices(
            "Which Applications", Binding { shown(all) } set: { picked = $0 },
            [
                (.toSend, "To Send (\(all.drafts.count.formatted()))"), (.active, "Active (\(active.formatted()))"),
                (.decided, "Decided (\((all.applications.count - active).formatted()))"), (.all, "All (\(all.applications.count.formatted()))"),
            ]
        )
        .pickerStyle(.segmented).labelsHidden()
    }

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    @ViewBuilder private func list(_ rows: [Application], _ shown: Shown) -> some View {
        if rows.isEmpty {
            if isSearching { ContentUnavailableView.search(text: search) } else { Nothing("No Applications", "paperplane", empty(shown)) }
        } else {
            table(rows.sorted(using: order))
        }
    }

    private func empty(_ shown: Shown) -> String {
        switch shown {
        case .decided: "No final answers yet."
        case .active: "No active applications. When you apply to something, click “I Applied” on the Jobs page."
        default: "No applications yet. When you apply to something, click “I Applied” on the Jobs page."
        }
    }

    private func table(_ rows: [Application]) -> some View {
        Table(rows, selection: $selection, sortOrder: $order) {
            TableColumn("Job", value: \.company) { CompanyAndTitle(company: $0.company, title: $0.title) }.width(min: 160, ideal: max(200, width - 1040))
            if width > 940 { TableColumn("Applied", value: \.appliedAt) { Text(day($0.appliedAt)) }.width(min: 80, ideal: 100, max: 140) }
            if width > 860 { TableColumn("Progress", value: \.stage.step) { StageTrack(stage: $0.stage, outcome: $0.outcome) }.width(130) }
            TableColumn("Got To") { application in
                RowChoices("How far \(application.company) got", stage(application), Stage.allCases) { $0.name }
            }
            .width(min: 130, ideal: 145, max: 200)
            TableColumn("Result") { application in
                RowChoices("Result at \(application.company)", outcome(application), application.stage.outcomes) { $0.name }
            }
            .width(min: 130, ideal: 145, max: 200)
            if width > 1080 { TableColumn("Fit", value: \.fit) { FitTrack(fit: $0.fit) }.width(90) }
            TableColumn("") { application in
                HStack(spacing: 14) {
                    OutsideButton("Open Site", application.applyUrl ?? application.url)
                    Button("Details…") { opened = application }
                }
                .inRow().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(150)
        }
        .contextMenu(forSelectionType: Application.ID.self) { ids in
            if let application = rows.first(where: { ids.contains($0.id) }) {
                Button("Details…") { opened = application }
                OutsideButton("Open Site", application.applyUrl ?? application.url)
            }
        } primaryAction: { ids in
            opened = rows.first { ids.contains($0.id) }
        }
        .anewForColumns(from: [860, 940, 1080], at: width)
    }

    private func stage(_ application: Application) -> Binding<Stage> {
        Binding { application.stage } set: { stage in change { try $0.changeApplication(application.id, stage: stage) } }
    }

    private func outcome(_ application: Application) -> Binding<Outcome> {
        Binding { application.outcome } set: { outcome in change { try $0.changeApplication(application.id, outcome: outcome) } }
    }

    private func change(_ change: @escaping @Sendable (Store) throws -> Application) {
        Task { _ = await work.run { [store] in try change(store) } }
    }
}

private struct CompanyAndTitle: View {
    let company: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(company).fontWeight(.medium).lineLimit(1)
            Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).help(title)
        }
        .padding(.vertical, 3)
    }
}

/// Applications an agent prepared. Nothing is sent until it's approved here.
private struct ToSend: View {
    let store: Store
    let width: CGFloat
    let drafts: [Draft]
    let isSearching: Bool
    @State private var work = Action()
    @State private var skipped: Set<Draft.ID> = []
    @State private var selection: Draft.ID?
    @State private var opened: Draft?
    @State private var attention: Attention?
    /// Empty puts the best matches first.
    @State private var order: [KeyPathComparator<Draft>] = []

    var body: some View {
        let drafts = attention == nil ? self.drafts : self.drafts.filter { $0.attention == attention }
        let isNarrowed = isSearching || attention != nil
        let ready = drafts.filter { $0.progress == .toApprove }
        let chosen = ready.filter { !skipped.contains($0.id) }
        Group {
            if drafts.isEmpty {
                Nothing(
                    isNarrowed ? "No Results" : "Nothing to Send", isNarrowed ? "magnifyingglass" : "paperplane",
                    isNarrowed ? "No application matches that search and filter." : "Applications an agent has prepared show up here for your approval.")
            } else {
                HStack(spacing: 16) {
                    Text(
                        attention != nil
                            ? "The filter hides everything else that’s waiting to be sent."
                            : ready.isEmpty
                            ? "Nothing is waiting for your approval right now."
                            : "Look through these and untick any you don’t want. An agent sends the approved ones on its next run."
                    ).note()
                    Spacer(minLength: 0)
                    if !ready.isEmpty {
                        Button("Approve \(chosen.count.formatted())") { approve(chosen) }.buttonStyle(.borderedProminent)
                            .disabled(work.isBusy || chosen.isEmpty)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                if let problem = work.problem { ProblemText(text: problem).padding(.horizontal, 20).padding(.bottom, 10) }
                table(order.isEmpty ? drafts : drafts.sorted(using: order))
            }
        }
        .toolbar { ToolbarItem { filter } }
        .sheet(item: $opened) { DraftSheet(store: store, draft: $0) }
    }

    private var filter: some View {
        Menu {
            AttentionFilter(shown: $attention)
        } label: {
            Label("Filter", systemImage: attention == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .pickerStyle(.inline).help("Filter by what the applications need from you")
    }

    private func table(_ drafts: [Draft]) -> some View {
        Table(drafts, selection: $selection, sortOrder: $order) {
            TableColumn("") { draft in
                if draft.progress == .toApprove {
                    Toggle("Include \(draft.title) at \(draft.company)", isOn: isIncluded(draft)).toggleStyle(.checkbox).labelsHidden()
                }
            }
            .width(24)
            TableColumn("Job", value: \.company) { CompanyAndTitle(company: $0.company, title: $0.title) }
                .width(min: 160, ideal: max(200, (width - 570) / 2))
            TableColumn("Progress", value: \.standing) { draft in
                if let progress = draft.progress { ProgressLabel(progress: progress, attention: draft.attention) }
            }
            .width(min: 100, ideal: 160, max: 200)
            TableColumn("Left to Do") { Text($0.leftToDo).lineLimit(2).help($0.leftToDo) }.width(min: 120, ideal: max(160, (width - 570) / 2))
            if width > 860 { TableColumn("Fit", value: \.fit) { FitTrack(fit: $0.fit) }.width(90) }
            TableColumn("") { draft in
                HStack(spacing: 14) {
                    if let file = draft.resume { ResumeButton(store: store, name: "Resume", file: file) }
                    Button("Review…") { opened = draft }
                }
                .inRow().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(150)
        }
        .contextMenu(forSelectionType: Draft.ID.self) { ids in
            if let draft = drafts.first(where: { ids.contains($0.id) }) {
                Button("Review…") { opened = draft }
                OutsideButton("Open Form", draft.formUrl)
            }
        } primaryAction: { ids in
            opened = drafts.first { ids.contains($0.id) }
        }
        .anewForColumns(from: [860], at: width)
    }

    private func isIncluded(_ draft: Draft) -> Binding<Bool> {
        Binding { !skipped.contains(draft.id) } set: { isIncluded in
            if isIncluded { skipped.remove(draft.id) } else { skipped.insert(draft.id) }
        }
    }

    private func approve(_ chosen: [Draft]) {
        Task { _ = await work.run { [store] in try store.approve(chosen.map { .init($0) }) } }
    }
}

private struct ApplicationDetails: View {
    let store: Store
    let application: Application
    @Environment(\.dismiss) private var dismiss
    @State private var work = Action()
    @State private var appliedAt: Date
    @State private var resume: String?
    @State private var notes: String
    @State private var resumes: [String] = []
    @State private var isRemoving = false

    init(store: Store, application: Application) {
        (self.store, self.application) = (store, application)
        _appliedAt = State(initialValue: application.appliedAt)
        _resume = State(initialValue: application.resume)
        _notes = State(initialValue: application.notes)
    }

    var body: some View {
        Dialog(application.company, problem: work.problem) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(application.title)
                    JobFactsLine([application.place, application.pay])
                }
                history
                Form {
                    DatePicker("Applied on:", selection: $appliedAt, in: ...Date.now, displayedComponents: .date)
                    if !choices.isEmpty {
                        HStack {
                            Choices("Resume sent:", $resume, (application.resume == nil ? [(nil, "Not Recorded")] : []) + choices.map { ($0, Self.name($0)) })
                            if let resume { ResumeButton(store: store, name: "Open", file: resume) }
                        }
                    }
                    TextField("Notes:", text: $notes, axis: .vertical).lineLimit(4...10)
                }
                OutsideButton("View Posting", application.url)
            }
        } buttons: {
            Button("I Didn’t Apply…", role: .destructive) { isRemoving = true }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            // Not on Return, which starts a new line in the notes.
            Button("Save") { save() }.buttonStyle(.borderedProminent)
        }
        .disabled(work.isBusy)
        .confirmationDialog("Remove this application?", isPresented: $isRemoving) {
            Button("Remove Application", role: .destructive) { finish { [application] in try $0.removeApplication(application.id) } }
        } message: {
            Text("This deletes the application with its history and notes. The job goes back to where it was before.")
        }
        .task { resumes = await Task.detached { [store] in store.resumeFiles().map(\.name) }.value }
    }

    private var choices: [String] { ([application.resume].compactMap { $0 } + resumes).unique }

    /// The folder says which job it was for, and its last part is a number.
    private static func name(_ file: String) -> String { file.split(separator: "/").first.map(String.init) ?? file }

    private var history: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(application.events.enumerated()), id: \.offset) { _, event in
                HStack(spacing: 8) {
                    Circle().fill(event.outcome.isActive || event.outcome == .offer ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .frame(width: 8, height: 8)
                    Text(event.stage.name + (event.outcome == .noResponse ? "" : " · \(event.outcome.name)"))
                    Spacer()
                    Text(day(event.at)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10).inset()
    }

    private func save() {
        // Noon, so the day stays the same in other time zones.
        let isSameDay = Calendar.current.isDate(appliedAt, inSameDayAs: application.appliedAt)
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: appliedAt) ?? appliedAt
        finish { [application, notes, resume] in
            _ = try $0.changeApplication(application.id, notes: notes, resume: resume, appliedAt: isSameDay ? nil : min(noon, .now))
        }
    }

    private func finish(_ change: @escaping @Sendable (Store) throws -> Void) {
        Task { if await work.run({ [store] in try change(store) }) != nil { dismiss() } }
    }
}
