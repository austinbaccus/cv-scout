import CVScoutCore
import SwiftUI

struct ApplicationsPage: View {
    private enum Shown: Hashable { case toSend, active, decided, all }

    private struct Everything: Sendable {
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
        VStack(alignment: .leading, spacing: 16) {
            if let problem = work.problem ?? live.problem { ProblemText(text: problem) }
            if let all = live.value {
                // Opens on what is waiting for the user, if anything is.
                let shown = picked ?? (all.drafts.contains { $0.progress?.isYours == true } ? .toSend : .active)
                toolbar(all, shown)
                if shown == .toSend {
                    ToSend(store: store, width: width, drafts: all.drafts.filter { $0.matches(search) }, isSearching: isSearching)
                } else {
                    list(all.applications.filter { (shown == .all || $0.outcome.isActive == (shown == .active)) && $0.matches(search) }, shown)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(24)
        .task {
            await live.follow(store) { db in Everything(applications: try store.applications(db, .all), drafts: try store.drafts(db)) }
        }
        // Once it's open, it stays where it is when the last one was approved.
        .onChange(of: live.value == nil) {
            if picked == nil, let all = live.value { picked = all.drafts.contains { $0.progress?.isYours == true } ? .toSend : .active }
        }
        .sheet(item: $opened) { ApplicationDetails(store: store, application: $0) }
    }

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    private func toolbar(_ all: Everything, _ shown: Shown) -> some View {
        let active = all.applications.count { $0.outcome.isActive }
        return HStack(spacing: 8) {
            Tabs(
                "Which applications", Binding { shown } set: { picked = $0 },
                [
                    (.toSend, "To send \(all.drafts.count.formatted())"), (.active, "Active \(active.formatted())"),
                    (.decided, "Decided \((all.applications.count - active).formatted())"), (.all, "All \(all.applications.count.formatted())"),
                ])
            Spacer(minLength: 8)
            SearchField(text: $search).frame(minWidth: 140, maxWidth: 280)
        }
    }

    @ViewBuilder private func list(_ rows: [Application], _ shown: Shown) -> some View {
        if rows.isEmpty {
            Text(isSearching ? "Nothing matches that search." : empty(shown)).note()
            Spacer()
        } else {
            table(rows.sorted(using: order))
        }
    }

    private func empty(_ shown: Shown) -> String {
        switch shown {
        case .decided: "No final answers yet."
        case .active: "No active applications. When you apply to something, press “I applied” on the Jobs page."
        default: "No applications yet. When you apply to something, press “I applied” on the Jobs page."
        }
    }

    private func table(_ rows: [Application]) -> some View {
        Table(rows, selection: $selection, sortOrder: $order) {
            TableColumn("Job", value: \.company) { CompanyAndTitle(company: $0.company, title: $0.title) }.width(min: 160, ideal: max(200, width - 1040))
            if width > 940 { TableColumn("Applied", value: \.appliedAt) { Text(day($0.appliedAt)).font(.mono(12)).foregroundStyle(RowColor(.ink)) }.width(min: 80, ideal: 100, max: 140) }
            if width > 860 { TableColumn("Progress", value: \.stage.step) { StageTrack(stage: $0.stage, outcome: $0.outcome) }.width(140) }
            TableColumn("Got to") { application in
                ScoutPicker("How far \(application.company) got", stage(application), Stage.allCases.map { ($0, $0.name) })
            }
            .width(min: 130, ideal: 145, max: 200)
            TableColumn("Result") { application in
                ScoutPicker("Result at \(application.company)", outcome(application), application.stage.outcomes.map { ($0, $0.name) })
            }
            .width(min: 130, ideal: 145, max: 200)
            if width > 1080 { TableColumn("Fit", value: \.fit) { FitTrack(fit: $0.fit) }.width(90) }
            TableColumn("") { application in
                HStack(spacing: 6) {
                    OutsideButton("Open site", application.applyUrl ?? application.url)
                    Button("Details") { opened = application }
                }
                .buttonStyle(.small)
            }
            .width(160)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: Application.ID.self) { ids in
            if let application = rows.first(where: { ids.contains($0.id) }) {
                Button("Details…") { opened = application }
                OutsideButton("Open Site", application.applyUrl ?? application.url)
            }
        } primaryAction: { ids in
            opened = rows.first { ids.contains($0.id) }
        }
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
            Text(company).font(.mono(13, weight: .semibold)).foregroundStyle(RowColor(.ink)).lineLimit(1)
            Text(title).font(.mono(11)).foregroundStyle(RowColor(.muted)).lineLimit(1).help(title)
        }
        .padding(.vertical, 4)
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

    var body: some View {
        let ready = drafts.filter { $0.progress == .toApprove }
        let chosen = ready.filter { !skipped.contains($0.id) }
        Group {
            if drafts.isEmpty {
                Text(
                    isSearching
                        ? "Nothing matches that search."
                        : "Nothing is waiting to be sent. Applications an agent has prepared show up here for your approval."
                ).note()
                Spacer()
            } else {
                HStack(spacing: 16) {
                    Text(
                        ready.isEmpty
                            ? "Nothing is waiting for your approval right now."
                            : "Look through these and untick any you don’t want. An agent sends the approved ones on its next run."
                    ).note()
                    Spacer(minLength: 0)
                    if !ready.isEmpty {
                        Button("Approve \(chosen.count.formatted())") { approve(chosen) }.buttonStyle(.scoutPrimary)
                            .disabled(work.isBusy || chosen.isEmpty)
                    }
                }
                if let problem = work.problem { ProblemText(text: problem) }
                table
            }
        }
        .sheet(item: $opened) { DraftSheet(store: store, draft: $0) }
    }

    private var table: some View {
        Table(drafts, selection: $selection) {
            TableColumn("") { draft in
                if draft.progress == .toApprove {
                    Toggle("Include \(draft.title) at \(draft.company)", isOn: isIncluded(draft)).toggleStyle(.checkbox).labelsHidden()
                }
            }
            .width(24)
            TableColumn("Job") { CompanyAndTitle(company: $0.company, title: $0.title) }.width(min: 160, ideal: max(200, (width - 520) / 2))
            TableColumn("Progress") { draft in if let progress = draft.progress { ProgressLabel(progress: progress) } }
                .width(min: 100, ideal: 110, max: 160)
            TableColumn("Left to do") { Text($0.leftToDo).font(.mono(12)).foregroundStyle(RowColor(.ink)).lineLimit(2).help($0.leftToDo) }.width(min: 120, ideal: max(160, (width - 520) / 2))
            if width > 860 { TableColumn("Fit") { FitTrack(fit: $0.fit) }.width(90) }
            TableColumn("") { draft in
                HStack(spacing: 6) {
                    if let file = draft.resume { ResumeButton(store: store, name: "Resume", file: file) }
                    Button("Look") { opened = draft }
                }
                .buttonStyle(.small).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(140)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: Draft.ID.self) { ids in
            if let draft = drafts.first(where: { ids.contains($0.id) }) {
                Button("Look…") { opened = draft }
                OutsideButton("Open Form", draft.formUrl)
            }
        } primaryAction: { ids in
            opened = drafts.first { ids.contains($0.id) }
        }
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
        Question(application.company) {
            Text(application.title)
            JobFactsLine([application.place, application.pay])
            OutsideButton("View posting", application.url).buttonStyle(.small)
            history
            VStack(alignment: .leading, spacing: 6) {
                Text("Applied on").microLabel()
                DatePicker("Applied on", selection: $appliedAt, in: ...Date.now, displayedComponents: .date).labelsHidden()
            }
            if !choices.isEmpty {
                HStack(alignment: .bottom, spacing: 8) {
                    LabeledPicker("Resume sent", $resume, (application.resume == nil ? [(nil, "Not recorded")] : []) + choices.map { ($0, Self.name($0)) })
                    if let resume { ResumeButton(store: store, name: "Open", file: resume).buttonStyle(.scout) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Notes").microLabel()
                TextBox(label: "Notes", text: $notes, lines: 4...10)
            }
            if let problem = work.problem { ProblemText(text: problem) }
            buttons.disabled(work.isBusy)
            if isRemoving { Text("This deletes the application with its history and notes. The job goes back to “Interested”.").note() }
        }
        .task { resumes = await Task.detached { [store] in store.resumeFiles().map(\.name) }.value }
    }

    private var choices: [String] { ([application.resume].compactMap { $0 } + resumes).unique }

    /// The folder says which job it was for, and its last part is a number.
    private static func name(_ file: String) -> String { file.split(separator: "/").first.map(String.init) ?? file }

    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(application.events.enumerated()), id: \.offset) { _, event in
                HStack(spacing: 12) {
                    Octagon().fill(event.outcome.isActive || event.outcome == .offer ? Color.brand : .cellOver).frame(width: 14, height: 14)
                    Text(event.stage.name + (event.outcome == .noResponse ? "" : " · \(event.outcome.name)"))
                    Spacer()
                    Text(day(event.at)).note()
                }
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hairline).frame(height: 1) }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("Save") { save() }.buttonStyle(.scoutPrimary)
            Button("Cancel") { dismiss() }.buttonStyle(.scout).keyboardShortcut(.cancelAction)
            Spacer()
            if isRemoving {
                Button("Remove it") { finish { [application] in try $0.removeApplication(application.id) } }.buttonStyle(.scoutDanger)
                Button("Keep it") { isRemoving = false }.buttonStyle(.scout)
            } else {
                Button("I didn’t apply") { isRemoving = true }.buttonStyle(.scout)
            }
        }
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
