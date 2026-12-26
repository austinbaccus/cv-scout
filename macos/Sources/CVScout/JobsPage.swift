import CVScoutCore
import SwiftUI

struct JobsPage: View {
    private static let rowHeight: CGFloat = 32

    let store: Store
    @State private var browser = JobBrowser()
    @State private var live = Live<JobPage>()
    @State private var work = Action()
    @State private var isAdding = false
    @FocusState private var hasKeys: Bool

    var body: some View {
        GeometryReader { page in
            let width = max(520, page.size.width * 0.62)
            HStack(spacing: 0) {
                list.frame(width: width)
                Rectangle().fill(Color.hairline).frame(width: 1)
                Group {
                    if let job = browser.current { JobView(store: store, id: job.id, isNarrow: page.size.width - width < 480) { browser.leave(job.id) }.id(job.id) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: browser.query) { [query = browser.query] in await live.follow(store) { db in try store.jobs(db, query) } }
        .onChange(of: live.value) { if let page = live.value { browser.show(page) } }
        .sheet(isPresented: $isAdding) { AddJob(store: store) { browser.open(.accepted) } }
    }

    private var list: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                toolbar
                if let problem = work.problem ?? live.problem { ProblemText(text: problem) }
            }
            .padding(20)
            Rectangle().fill(Color.hairline).frame(height: 1)
            GeometryReader { area in
                table(area.size.width)
                    // The header takes one row.
                    .onChange(of: area.size.height, initial: true) { browser.fit(rows: Int(area.size.height / Self.rowHeight) - 1) }
            }
            .focusable().focusEffectDisabled().focused($hasKeys)
            .onKeyPress(phases: [.down, .repeat]) { press($0) }
            .onAppear { hasKeys = true }
            Rectangle().fill(Color.hairline).frame(height: 1)
            pager
        }
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Tabs(
                    "Which jobs", Binding { browser.list } set: { browser.open($0); hasKeys = true },
                    [(.new, "To review"), (.held, "Held"), (.accepted, "Interested"), (.rejected, "Not interested")])
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                SearchField(text: $browser.search).onSubmit { hasKeys = true }
                ScoutPicker("Remote", $browser.remote, [(nil, "Remote or not"), (true, "Remote: yes"), (false, "Remote: no")])
                Button("Add a job") { isAdding = true }.buttonStyle(.scout).fixedSize()
            }
        }
    }

    // MARK: - Keys

    /// Q and E turn the page. W, A, S, D and the arrow keys move between jobs.
    private func press(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .upArrow, .leftArrow: browser.step(-1)
        case .downArrow, .rightArrow: browser.step(1)
        default:
            switch press.characters.lowercased() {
            case "q": browser.turnPage(-1)
            case "e": browser.turnPage(1)
            case "w", "a": browser.step(-1)
            case "s", "d": browser.step(1)
            default: return .ignored
            }
        }
        return .handled
    }

    // MARK: - The list

    private struct Column: Identifiable {
        let id: JobSort
        let name: String
        let width: CGFloat?
        var isNumber = false
    }

    /// Without room for everything, where and when matter least.
    private func columns(_ width: CGFloat) -> [Column] {
        let isInterested = browser.list == .accepted
        var columns = [Column(id: .title, name: "Title", width: nil), Column(id: .company, name: "Company", width: width > 620 ? 120 : 108)]
        if width > 760 { columns.append(Column(id: .location, name: "Location", width: width * 0.16)) }
        if width > (isInterested ? 1060 : 900) { columns.append(Column(id: .workplace, name: "Mode", width: 76)) }
        if width > 620 { columns.append(Column(id: .pay, name: "Pay", width: 104, isNumber: true)) }
        if width > (isInterested ? 960 : 700) { columns.append(Column(id: .posted, name: "Posted", width: 96, isNumber: true)) }
        // The job next to the list shows the fit too.
        if width > 620 || !isInterested { columns.append(Column(id: .fit, name: "Fit", width: 84)) }
        if isInterested { columns.append(Column(id: .progress, name: "Progress", width: 108)) }
        return columns
    }

    @ViewBuilder private func table(_ width: CGFloat) -> some View {
        if let jobs = browser.jobs {
            if jobs.isEmpty {
                Text(empty).note().padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                let columns = columns(width)
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        ForEach(columns) { header($0) }
                        Color.clear.frame(width: 84, height: 1)
                    }
                    .padding(.horizontal, 12).frame(height: Self.rowHeight)
                    ForEach(jobs) { job in
                        JobRow(
                            job: job, isCurrent: job.id == browser.current?.id, cells: columns.map { ($0.id, $0.width, $0.isNumber) },
                            pick: { browser.pick(job.id); hasKeys = true }, decide: { decide(job, accept: $0) }, approve: { approve(job) }
                        )
                        .frame(height: Self.rowHeight)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
            }
        } else {
            Color.clear
        }
    }

    private func header(_ column: Column) -> some View {
        let isSorted = browser.sort == column.id
        return Button {
            browser.sort(by: column.id)
        } label: {
            Text(column.name + (isSorted ? browser.isDescending ? " ↓" : " ↑" : "")).font(.mono(11)).tracking(0.88).textCase(.uppercase)
                .foregroundStyle(isSorted ? Color.ink : .mutedSoft).lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: column.isNumber ? .trailing : .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: column.width)
        .accessibilityLabel("Sort by \(column.name)")
        .accessibilityValue(isSorted ? browser.isDescending ? "Descending" : "Ascending" : "")
    }

    private var empty: String {
        if !browser.search.isEmpty || browser.remote != nil { return "No job matches that search and filter." }
        return switch browser.list {
        case .new: "Every job found so far has been reviewed."
        case .held: "Nothing is held back. “To review” shows two jobs per company, and any others wait here until it’s their turn."
        case .accepted: "Nothing here yet. Jobs you or an agent pick under “To review” wait here until you apply."
        case .rejected, .all: "No jobs here."
        }
    }

    private var pager: some View {
        HStack {
            Button("Previous  Q") { browser.turnPage(-1) }.disabled(browser.pageNumber == 0)
            Spacer()
            Text("Page \(browser.pageNumber + 1) of \(browser.pageCount.formatted())").microLabel()
            Spacer()
            Button("Next  E") { browser.turnPage(1) }.disabled(browser.pageNumber + 1 >= browser.pageCount)
        }
        .buttonStyle(.small).padding(.horizontal, 20).padding(.vertical, 12)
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

private struct JobRow: View {
    let job: Job
    let isCurrent: Bool
    let cells: [(id: JobSort, width: CGFloat?, isNumber: Bool)]
    let pick: () -> Void
    let decide: (Bool) -> Void
    let approve: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 16) {
            ForEach(cells, id: \.id) { cell in
                content(cell.id).frame(maxWidth: .infinity, alignment: cell.isNumber ? .trailing : .leading).frame(width: cell.width)
            }
            buttons.frame(width: 84, alignment: .trailing)
        }
        .font(.mono(12)).foregroundStyle(Color.muted).lineLimit(1)
        .padding(.horizontal, 12).frame(maxHeight: .infinity)
        .background(isCurrent || isHovered ? Color.rowHover : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) { if isCurrent { Rectangle().fill(Color.brand).frame(width: 3) } }
        .contentShape(Rectangle())
        .onTapGesture(perform: pick)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityAction(.default, pick)
    }

    @ViewBuilder private func content(_ column: JobSort) -> some View {
        switch column {
        case .title, .best: Text(job.title).foregroundStyle(Color.ink).help(job.title)
        case .company: Text(job.company).help(job.company)
        case .location: Text(job.location ?? "").help(job.location ?? "")
        case .workplace: Text(job.workMode ?? "")
        case .pay: Text(job.pay ?? "")
        case .posted: Text(job.postedAt.map(ago) ?? "")
        case .fit: FitTrack(fit: job.fit, reason: job.fitReason)
        case .progress: if let progress = job.progress { ProgressLabel(progress: progress) }
        }
    }

    private var buttons: some View {
        HStack(spacing: 2) {
            if job.applicationId == nil {
                if job.status != .accepted {
                    IconButton("hand.thumbsup", "I'm interested", "Interested in \(job.title)") { decide(true) }
                } else {
                    let isApproved = job.progress == .approved
                    IconButton(isApproved ? "checkmark.square.fill" : "checkmark", approvalHelp, "Approve the application for \(job.title)", action: approve)
                        .disabled(!isApproved && (job.progress != .toApprove || job.closedAt != nil))
                }
                if job.status != .rejected {
                    IconButton("hand.thumbsdown", "Not interested", "Not interested in \(job.title)") { decide(false) }
                }
            }
            IconButton("arrow.up.right.square", "Open the posting", "Open the posting for \(job.title)") {
                if let url = webLink(job.url) { NSWorkspace.shared.open(url) }
            }
        }
    }

    private var approvalHelp: String {
        if job.progress == .approved { return "Approved. Click to undo" }
        if job.closedAt != nil { return "This posting was taken down" }
        return job.progress == .toApprove ? "Approve the application, so an agent sends it" : "Can be approved once the application is prepared"
    }
}

struct IconButton: View {
    let icon: String
    let help: String
    let label: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ icon: String, _ help: String, _ label: String, action: @escaping () -> Void) {
        (self.icon, self.help, self.label, self.action) = (icon, help, label, action)
    }

    var body: some View {
        Button {
            // The next row slides under the pointer after a decision, so the second half of a double click must not decide it too.
            if (NSApp.currentEvent?.type != .leftMouseUp) || (NSApp.currentEvent?.clickCount ?? 1) < 2 { action() }
        } label: {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(isHovered && isEnabled ? Color.ink : .muted)
                .frame(width: 26, height: 26)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isHovered && isEnabled ? Color.borderStrong : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(isEnabled ? 1 : 0.35).onHover { isHovered = $0 }.help(help).accessibilityLabel(label)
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
        Question("Add a job") {
            ScoutField("Web address", text: $url)
            ScoutField("Job title", text: $title)
            ScoutField("Company", text: $company)
            ScoutField("Location (optional)", text: $location)
            if let problem = work.problem { ProblemText(text: problem) }
            HStack(spacing: 8) {
                Button("Add job") { add() }.buttonStyle(.scoutPrimary).keyboardShortcut(.defaultAction)
                    .disabled(work.isBusy || url.isEmpty || title.isEmpty || company.isEmpty)
                Button("Cancel") { dismiss() }.buttonStyle(.scout).keyboardShortcut(.cancelAction)
            }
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
