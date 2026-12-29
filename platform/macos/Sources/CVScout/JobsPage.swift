import CVScoutCore
import SwiftUI

/// Where every job is, from being found to being applied to. The jobs of a circle show below it.
struct JobsPage: View {
    let store: Store
    @State private var browser = JobBrowser()
    @State private var counts = Live<[JobStage: Int]>()

    var body: some View {
        PageHalves(isOpen: browser.stage != nil) {
            VStack(spacing: 0) {
                if let problem = counts.problem { ProblemText(text: problem).padding(20) }
                if browser.stage != nil, without.contains("circles") { Color.clear } else { Pipeline(counts: counts.value, open: browser.stage) { stage in
                    browser.open(stage == browser.stage ? nil : stage)
                    stopTyping()
                } }
            }
        } jobs: {
            if let stage = browser.stage { StageJobs(store: store, stage: stage, browser: $browser) }
        }
        .task { await counts.follow(store) { db in try store.jobsPerStage(db) } }
    }
}

/// The circles with the open list below them. Only this is made again for each size that the window gets while the user drags its
/// edge. The views in it are made before, so SwiftUI sees that they are the same, and only lays them out. speed_test.sh measures it.
private struct PageHalves<Circles: View, Jobs: View>: View {
    let isOpen: Bool
    let circles: Circles
    let jobs: Jobs

    init(isOpen: Bool, @ViewBuilder circles: () -> Circles, @ViewBuilder jobs: () -> Jobs) {
        (self.isOpen, self.circles, self.jobs) = (isOpen, circles(), jobs())
    }

    var body: some View {
        GeometryReader { page in
            VStack(spacing: 0) {
                circles.frame(maxWidth: .infinity, maxHeight: isOpen ? min(max(276, (page.size.height * 0.36).rounded()), 340) : .infinity)
                if isOpen {
                    Divider()
                    jobs.frame(maxHeight: .infinity).frame(width: page.size.width, alignment: .leading)
                }
            }
        }
    }
}

/// The list with the picked job next to it. Like PageHalves, only this is made again for each size.
private struct ListHalves<List: View, Side: View>: View {
    let list: List
    let side: Side

    init(@ViewBuilder list: () -> List, @ViewBuilder side: () -> Side) { (self.list, self.side) = (list(), side()) }

    var body: some View {
        GeometryReader { area in
            // The two halves ask for exactly this much together, or the split view gets wider than the window.
            let width = area.size.width
            HSplitView {
                list.frame(minWidth: 420, idealWidth: max(420, width * 0.6), maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                side.frame(minWidth: 300, idealWidth: max(300, width * 0.4), maxWidth: max(300, width - 420), minHeight: 0, maxHeight: .infinity)
            }
        }
    }
}

/// Sorts by a column. The database does the sorting, because it only hands over one page.
private struct JobOrder: SortComparator {
    let column: JobSort
    var order: SortOrder

    init(_ column: JobSort, _ order: SortOrder = .forward) { (self.column, self.order) = (column, order) }

    func compare(_ a: Job, _ b: Job) -> ComparisonResult { .orderedSame }
}

/// The jobs of one circle, with the picked one next to them.
private struct StageJobs: View {
    /// What the table makes of a row, and its header.
    private static let rowHeight: CGFloat = 28
    private static let headerHeight: CGFloat = 32
    /// The widths of the list from which more columns fit.
    private static let rooms: [CGFloat] = [600, 680, 740, 860, 900, 1000]

    let store: Store
    let stage: JobStage
    @Binding var browser: JobBrowser
    @State private var live = Live<JobPage>()
    @State private var work = Action()
    @State private var isAdding = false
    /// What the sizes of the two halves mean for what they show. A size itself would make the page again for each step of a resize.
    @State private var isNarrow = false
    @State private var room: CGFloat?
    @State private var fittingRows: Int?

    var body: some View {
        ListHalves {
            list
        } side: {
            // An overlay, because the split view asks for the size, and measuring a long description for that takes long.
            Color.clear.overlay {
                if !without.contains("job"), let job = browser.current { JobView(store: store, id: job.id, isNarrow: isNarrow) { browser.leave(job.id) }.id(job.id) }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width < 480 } action: { isNarrow = $0 }
        }
        .search($browser.search)
        .toolbar {
            ToolbarItem { filter }
            // Nobody has rated a job that was just added, so that's where it shows up.
            if stage == .found {
                ToolbarItem { Button("Add Job", systemImage: "plus") { isAdding = true }.help("Add a job you found yourself") }
            }
        }
        .focusedSceneValue(\.pageCommands, stage == .found ? [PageCommand(name: "Add Job…", key: "n") { isAdding = true }] : [])
        .task(id: browser.query) { [query = browser.query] in await live.follow(store) { db in try store.jobs(db, query) } }
        .onChange(of: live.value) { if let page = live.value { browser.show(page) } }
        .onPageKey(press)
        .sheet(isPresented: $isAdding) { AddJob(store: store) { browser.open(.found) } }
    }

    private var list: some View {
        VStack(spacing: 0) {
            header
            if let problem = work.problem ?? live.problem { ProblemText(text: problem).padding(.horizontal, 16).padding(.bottom, 8) }
            Color.clear.overlay { if !without.contains("table"), let room { if without.contains("exact") { table(room).steppedWhileResizing() } else { table(room) } } }
            .onGeometryChange(for: CGFloat.self) { area in Self.rooms.last { $0 < area.size.width } ?? 0 } action: { room = $0 }
            .onGeometryChange(for: Int.self) { Int(($0.size.height - Self.headerHeight) / Self.rowHeight) } action: { fittingRows = $0 }
        }
        .task(id: fittingRows) {
            guard let fittingRows else { return }
            // Another number of rows reads the jobs again, so that waits until the user is done resizing.
            if browser.jobs != nil { try? await Task.sleep(for: .milliseconds(150)) }
            if !Task.isCancelled { browser.fit(rows: fittingRows) }
        }
    }

    private var filter: some View {
        let isOn = browser.list != .all || browser.remote != nil || browser.attention != nil
        return Menu {
            if stage.isBeforeResume {
                Choices(
                    "Which Jobs", Binding { browser.list } set: { browser.narrow(to: $0) },
                    [(.all, "All"), (.new, "To Review"), (.held, "Held"), (.accepted, "Interested")])
            }
            if stage == .needsAttention { AttentionFilter(shown: $browser.attention) }
            Choices("Remote", $browser.remote, [(nil, "Remote or Not"), (true, "Only Remote"), (false, "Not Remote")])
        } label: {
            Label("Filter", systemImage: isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .pickerStyle(.inline).help("Filter the jobs")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(stage.name).font(.headline)
            Text(count(browser.total, "job")).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            // The smoke test reads it.
            Text("Page \(browser.pageNumber + 1) of \(browser.pageCount.formatted())").foregroundStyle(.secondary).monospacedDigit()
            ControlGroup {
                Button("Previous Page", systemImage: "chevron.left") { browser.turnPage(-1) }.disabled(browser.pageNumber == 0).help("Previous page (Q)")
                Button("Next Page", systemImage: "chevron.right") { browser.turnPage(1) }.disabled(browser.pageNumber + 1 >= browser.pageCount)
                    .help("Next page (E)")
            }
            .controlGroupStyle(.navigation).fixedSize()
            Button("Close List", systemImage: "xmark") { close() }.buttonStyle(.borderless).help("Close the list (Esc)")
        }
        .labelStyle(.iconOnly).lineLimit(1).padding(.horizontal, 16).padding(.vertical, 8)
    }

    // MARK: - Keys

    private func close() {
        browser.open(nil)
        stopTyping()
    }

    /// Q and E turn the page. W, A, S, D and the arrow keys move between jobs. Escape closes the list.
    private func press(_ event: NSEvent) -> Bool {
        switch event.specialKey {
        case .upArrow, .leftArrow: browser.step(-1)
        case .downArrow, .rightArrow: browser.step(1)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "q": browser.turnPage(-1)
            case "e": browser.turnPage(1)
            case "w", "a": browser.step(-1)
            case "s", "d": browser.step(1)
            case "\u{1B}": close()
            default: return false
            }
        }
        return true
    }

    // MARK: - The list

    private var order: Binding<[JobOrder]> {
        Binding {
            // Without a column, the best matches come first.
            browser.sort == .best ? [] : [JobOrder(browser.sort, browser.isDescending ? .reverse : .forward)]
        } set: { new in
            if let column = new.first?.column ?? (browser.sort == .best ? nil : browser.sort) { browser.sort(by: column) }
        }
    }

    private var selection: Binding<Job.ID?> {
        Binding { browser.current?.id } set: { if let id = $0 { browser.pick(id) } }
    }

    @ViewBuilder private func table(_ room: CGFloat) -> some View {
        if let jobs = browser.jobs {
            if jobs.isEmpty {
                let isFiltered = !browser.search.isEmpty || browser.remote != nil || browser.attention != nil
                Nothing(isFiltered ? "No Results" : "No Jobs", isFiltered ? "magnifyingglass" : "briefcase", empty)
            } else {
                rows(jobs, room)
            }
        } else {
            Color.clear
        }
    }

    /// Without room for everything, where and when matter least. `room` is the last of `rooms` that the list is wider than.
    private func rows(_ jobs: [Job], _ room: CGFloat) -> some View {
        let hasProgress = stage.isUnderway
        return Table(jobs, selection: selection, sortOrder: order) {
            TableColumn("Title", sortUsing: JobOrder(.title)) { job in Text(job.title).lineLimit(1).help(job.title).frame(height: 20) }
                .width(min: 120, ideal: max(140, room * 0.3))
            TableColumn("Company", sortUsing: JobOrder(.company)) { quiet($0.company) }.width(min: 80, ideal: 110)
            if room >= 740 { TableColumn("Location", sortUsing: JobOrder(.location)) { quiet($0.location ?? "") }.width(min: 80, ideal: room * 0.14) }
            if room >= (hasProgress ? 1000 : 860) { TableColumn("Mode", sortUsing: JobOrder(.workplace)) { quiet($0.workMode ?? "") }.width(min: 60, ideal: 70) }
            if room >= 600 { TableColumn("Pay", sortUsing: JobOrder(.pay, .reverse)) { quiet($0.pay ?? "") }.width(min: 80, ideal: 96) }
            if room >= (hasProgress ? 900 : 680) { TableColumn("Posted", sortUsing: JobOrder(.posted, .reverse)) { quiet($0.postedAt.map(ago) ?? "") }.width(min: 66, ideal: 78) }
            // The job next to the list shows the fit too.
            if room >= 600 || !hasProgress { TableColumn("Fit", sortUsing: JobOrder(.fit, .reverse)) { FitTrack(fit: $0.fit, reason: $0.fitReason) }.width(min: 64, ideal: 68, max: 90) }
            if hasProgress {
                TableColumn("Progress", sortUsing: JobOrder(.progress)) { job in
                    if let progress = job.progress { ProgressLabel(progress: progress, attention: job.attention) }
                }
                .width(min: 90, ideal: stage == .needsAttention ? 164 : 116)
            }
            TableColumn("") { buttons($0) }.width(84)
        }
        .contextMenu(forSelectionType: Job.ID.self) { ids in
            if let job = jobs.first(where: { ids.contains($0.id) }) { menu(job) }
        }
    }

    private func quiet(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).lineLimit(1).help(text) }

    private func canApprove(_ job: Job) -> Bool { job.progress == .approved || (job.progress == .toApprove && job.closedAt == nil) }

    private func buttons(_ job: Job) -> some View {
        HStack(spacing: 8) {
            if job.applicationId == nil {
                if job.status != .accepted {
                    IconButton("hand.thumbsup", "I’m interested: make its resume sooner", "Interested in \(job.title)") { decide(job, accept: true) }
                } else if stage.isBeforeResume {
                    IconButton("hand.thumbsup.fill", "Picked, so its resume is made sooner", "\(job.title) is picked") {}.disabled(true)
                } else {
                    IconButton(
                        job.progress == .approved ? "checkmark.circle.fill" : "checkmark.circle", approvalHelp(job),
                        "Approve the application for \(job.title)"
                    ) { approve(job) }
                    .disabled(!canApprove(job))
                }
                if job.status != .rejected {
                    IconButton("hand.thumbsdown", "Not interested", "Not interested in \(job.title)") { decide(job, accept: false) }
                }
            }
            IconButton("safari", "Open the posting", "Open the posting for \(job.title)") { visit(job) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private func menu(_ job: Job) -> some View {
        Button("Open Posting") { visit(job) }
        if job.applicationId == nil {
            Divider()
            if job.status != .accepted {
                Button("Interested") { decide(job, accept: true) }
            } else if !stage.isBeforeResume {
                Button(job.progress == .approved ? "Take Back Approval" : "Approve Application") { approve(job) }.disabled(!canApprove(job))
            }
            if job.status != .rejected { Button("Not Interested") { decide(job, accept: false) } }
        }
    }

    private func visit(_ job: Job) { if let url = webLink(job.url) { NSWorkspace.shared.open(url) } }

    private func approvalHelp(_ job: Job) -> String {
        if job.progress == .approved { return "Approved. Click to undo" }
        if job.closedAt != nil { return "This posting was taken down" }
        return job.progress == .toApprove ? "Approve the application, so an agent sends it" : "Can be approved once the application is prepared"
    }

    private var empty: String {
        if !browser.search.isEmpty || browser.remote != nil || browser.attention != nil { return "No job matches that search and filter." }
        return switch browser.list {
        case .new: "Nothing to review here."
        case .held: "Nothing is held back here. “To review” shows twelve jobs per company, and any others are held until it’s their turn."
        case .accepted: "None of the jobs here have been picked yet."
        case .rejected, .all: stage.whenEmpty
        }
    }

    // MARK: - Deciding

    private func decide(_ job: Job, accept: Bool) {
        browser.leave(job.id)
        Task { _ = await work.run { [store] in try store.judge(job.id, accept: accept, by: .user) } }
    }

    /// Approving clears the application to be sent. It can be taken back until an agent starts sending it.
    private func approve(_ job: Job) {
        Task {
            _ = await work.run { [store] in
                if job.progress == .approved {
                    try store.takeBackApproval(job: job.id)
                } else {
                    try store.approve([.init(try store.draft(forJob: job.id))])
                }
            }
        }
    }
}

/// A small button in a table row.
private struct IconButton: View {
    let icon: String
    let help: String
    let label: String
    let action: () -> Void

    init(_ icon: String, _ help: String, _ label: String, action: @escaping () -> Void) {
        (self.icon, self.help, self.label, self.action) = (icon, help, label, action)
    }

    var body: some View {
        Button {
            // The next row slides under the pointer after a decision, so the second half of a double click must not decide it too.
            if (NSApp.currentEvent?.type != .leftMouseUp) || (NSApp.currentEvent?.clickCount ?? 1) < 2 { action() }
        } label: {
            Image(systemName: icon).frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(help).accessibilityLabel(label)
    }
}

private struct AddJob: View {
    let store: Store
    let added: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var work = Action()
    @State private var url = ""
    @State private var title = ""
    @State private var company = ""
    @State private var location = ""

    var body: some View {
        Dialog("Add a Job", problem: work.problem) {
            Form {
                TextField("Web address:", text: $url)
                TextField("Job title:", text: $title)
                TextField("Company:", text: $company)
                TextField("Location:", text: $location, prompt: Text("Optional"))
            }
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Add Job") { add() }.keyboardShortcut(.defaultAction)
                .disabled(work.isBusy || url.isEmpty || title.isEmpty || company.isEmpty)
        }
    }

    private func add() {
        Task {
            let job = await work.run { [store, url, title, company, location] in
                try store.addJob(url: url, title: title, company: company, location: location)
            }
            guard job != nil else { return }
            added()
            dismiss()
        }
    }
}
