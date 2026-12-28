import CVScoutCore
import SwiftUI

/// One job with its description, and what can be done about it.
struct JobView: View {
    private struct Shown: Sendable {
        let job: Job
        let resume: Resume?
        let screening: Screening?
    }

    let store: Store
    let id: Job.ID
    let isNarrow: Bool
    /// Called right before a decision that takes the job off the list.
    let leaves: () -> Void
    @State private var live = Live<Shown>()
    @State private var work = Action()
    /// The user probably filled in the form, so "I applied" stands out.
    @State private var hasOpenedForm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let problem = live.problem { ProblemText(text: problem) }
                if let shown = live.value {
                    head(shown.job)
                    if let problem = work.problem { ProblemText(text: problem) }
                    notes(shown.job)
                    Steps(store: store, job: shown.job, resume: shown.resume, screening: shown.screening, isNarrow: isNarrow)
                    Rectangle().fill(Color.hairline).frame(height: 1)
                    Text(shown.job.description ?? missing(shown.job)).font(.mono()).lineSpacing(5).textSelection(.enabled)
                        .frame(maxWidth: 900, alignment: .leading)
                }
            }
            .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            await live.follow(store) { [id] db in
                let resume = try store.resume(db, forJob: id)
                return Shown(job: try store.job(db, id), resume: resume, screening: try resume.flatMap { try store.screening(db, ofResume: $0.id) })
            }
        }
    }

    @ViewBuilder private func head(_ job: Job) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(job.company).microLabel()
            Heading(job.title, size: 24).fixedSize(horizontal: false, vertical: true)
            JobFactsLine([
                job.place, job.pay ?? "Pay not stated", job.postedAt.map { "Posted \(day($0))" }, job.sourceName.map { "From \($0)" },
            ])
            FlowRow {
                Button("Open application") {
                    if let url = webLink(job.applyUrl ?? job.url) { NSWorkspace.shared.open(url) }
                    hasOpenedForm = true
                }
                .buttonStyle(.scoutPrimary)
                if job.applicationId != nil {
                    Text("Applied").microLabel().frame(height: 35)
                } else {
                    Button("I applied") { act { _ = try $0.addApplication(job: job.id) } }.buttonStyle(ScoutButtonStyle(kind: hasOpenedForm ? .primary : .secondary))
                    if job.status != .accepted { Button("Interested") { act { _ = try $0.judge(job.id, accept: true, by: .user) } }.buttonStyle(.scout) }
                    if job.status != .rejected { Button("Not interested") { act { _ = try $0.judge(job.id, accept: false, by: .user) } }.buttonStyle(.scout) }
                }
                if let form = job.applyUrl, form != job.url { OutsideButton("View posting", job.url).buttonStyle(.scout) }
            }
            .disabled(work.isBusy)
        }
    }

    @ViewBuilder private func notes(_ job: Job) -> some View {
        if let closed = job.closedAt { Banner("This posting was taken down \(ago(closed)).") }
        if let decider = job.decidedBy {
            let by = switch decider {
            case .filter: "Rejected by the filter"
            case .agent: "Reviewed by an agent"
            case .user: "Decided by you"
            }
            Text(by + (job.rank.map { ", rank \($0)" } ?? "") + (job.reason.map { ": \($0)" } ?? "")).note().textSelection(.enabled)
        }
    }

    private func missing(_ job: Job) -> String {
        job.decidedBy == .filter
            ? "The description isn't kept for jobs the filter rejects. View the posting to read it."
            : "No description was saved. View the posting to read it."
    }

    private func act(_ change: @escaping @Sendable (Store) throws -> Void) {
        leaves()
        Task { _ = await work.run { [store] in try change(store) } }
    }
}

/// A job's fit and, once the user is interested, how far its resume and application are.
private struct Steps: View {
    let store: Store
    let job: Job
    let resume: Resume?
    let screening: Screening?
    let isNarrow: Bool
    @State private var work = Action()
    @State private var isAsking = false
    @State private var feedback = ""
    @State private var showsRequirements = false
    @State private var opened: Draft?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            step("Fit") {
                HStack(spacing: 8) {
                    ScoutPicker("Fit", fit, (job.fit == 0 ? [0] : []).map { ($0, fitNames[$0]) } + [5, 4, 3, 2, 1].map { ($0, fitNames[$0]) })
                    if !isNarrow { FitTrack(fit: job.fit) }
                }
                let reason = job.fitBy == .user ? "Rated by you" : job.fitReason
                if let reason { Text(reason).note() }
            }
            if job.status == .accepted, job.applicationId == nil {
                step("Resume") {
                    resumeState
                    if isAsking { request }
                }
                if resume?.state == .ready { step("Screening") { screeningState } }
                step("Application") {
                    if let progress = job.progress, [.needsYou, .toApprove, .approved, .sending, .checkSent].contains(progress) {
                        HStack(spacing: 12) {
                            ProgressLabel(progress: progress)
                            Button("Look at it") { look() }.buttonStyle(.small)
                        }
                    } else {
                        Text("Not started").note()
                    }
                }
            }
        }
        .disabled(work.isBusy)
        .sheet(item: $opened) { DraftSheet(store: store, draft: $0) }
        if let problem = work.problem { ProblemText(text: problem) }
    }

    private func step(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
        return layout {
            Text(name).font(.mono(12)).foregroundStyle(Color.mutedSoft).frame(width: 90, alignment: .leading).frame(minHeight: isNarrow ? 0 : 25)
            VStack(alignment: .leading, spacing: 8) { content() }
        }
    }

    private var fit: Binding<Int> {
        Binding { job.fit } set: { fit in
            guard fit != 0 else { return }
            Task { _ = await work.run { [store, job] in try store.rate(job.id, fit: fit, by: .user) } }
        }
    }

    @ViewBuilder private var resumeState: some View {
        switch resume?.state {
        case .ready:
            HStack(spacing: 8) {
                if let file = resume?.file { ResumeButton(store: store, name: "Open resume", file: file).buttonStyle(.small) }
                if !isAsking { Button("Ask for changes") { isAsking = true }.buttonStyle(.small) }
            }
        case .waiting: Text("Being checked and laid out").note()
        case .failed: Text("An agent will try again. \(resume?.problems.joined(separator: ". ") ?? "")").note()
        case .sentBack: Text("An agent will change it. You asked: \(resume?.feedback ?? "")").note()
        case nil: Text("Not made yet").note()
        }
    }

    /// What an agent said that the employer's software would.
    @ViewBuilder private var screeningState: some View {
        if let resume, let screening {
            Text(verdict(screening)).font(.mono(12)).foregroundStyle(job.progress == .decideResume ? Color.brandInk : .ink)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(screening.reasons, id: \.self) { Text($0).note().textSelection(.enabled) }
            HStack(spacing: 8) {
                if job.progress == .needsRewrite || job.progress == .decideResume {
                    Button("Use it anyway") { overrule(resume) }.buttonStyle(.small).help("Go on to the application with this resume")
                }
                if !screening.requirements.isEmpty {
                    Button(showsRequirements ? "Hide the details" : "Show the details") { showsRequirements.toggle() }.buttonStyle(.small)
                        // The smoke test finds it by this.
                        .accessibilityIdentifier("screening-details")
                }
            }
            if showsRequirements { details(screening) }
        } else {
            Text(job.progress == .toScreen ? "Not screened yet" : "Not screened").note()
        }
    }

    private func verdict(_ screening: Screening) -> String {
        if screening.overruledAt != nil { return "It didn’t pass, and you’re using it anyway." }
        return switch screening.verdict {
        case .interview: "An employer’s AI would probably pick it for an interview."
        case .improve where job.progress == .needsRewrite: "It probably wouldn’t get an interview yet. An agent will improve it."
        case .improve: "It probably wouldn’t get an interview, also after \(Store.rewrites) rewrites. Use it anyway, ask for changes, or drop the job."
        case .unqualified: "It probably wouldn’t get an interview, because the job requires something it doesn’t show. Use it anyway, ask for changes, or drop the job."
        }
    }

    private func details(_ screening: Screening) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(screening.requirements.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    let (icon, name) = switch item.shown {
                    case .yes: ("checkmark", "Shown")
                    case .weakly: ("minus", "Shown weakly")
                    case .no: ("xmark", "Not shown")
                    }
                    Image(systemName: icon).font(.system(size: 10, weight: .bold)).frame(width: 12)
                        .foregroundStyle(item.shown == .yes ? Color.muted : .brandInk).help(name).accessibilityLabel(name)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.requirement + (item.required ? "" : " (nice to have)")).font(.mono(12)).fixedSize(horizontal: false, vertical: true)
                        if let line = item.line { Text("“\(line)”").note() }
                    }
                }
            }
            if !screening.changes.isEmpty {
                Text("What would help").microLabel()
                ForEach(screening.changes, id: \.self) { Text($0).note() }
            }
            Text("This is an agent’s estimate. Employers use different software.").note()
        }
        .textSelection(.enabled).frame(maxWidth: 620, alignment: .leading)
    }

    private func overrule(_ resume: Resume) {
        Task { _ = await work.run { [store, job] in try store.overruleScreening(job: job.id, resume: resume.id) } }
    }

    private var request: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What should change?").note()
            TextBox(label: "What should change", text: $feedback, lines: 3...8)
            HStack(spacing: 8) {
                Button("Send back") {
                    Task {
                        guard await work.run({ [store, job, feedback] in try store.sendBackResume(job: job.id, feedback: feedback) }) != nil else { return }
                        (isAsking, feedback) = (false, "")
                    }
                }
                .disabled(feedback.isEmpty)
                Button("Cancel") { isAsking = false }
            }
            .buttonStyle(.small)
        }
        .frame(maxWidth: 520)
    }

    private func look() { Task { opened = await work.run { [store, job] in try store.draft(forJob: job.id) } } }
}

/// Short facts next to each other.
struct JobFactsLine: View {
    let facts: [String]

    init(_ facts: [String?]) { self.facts = facts.compactMap { $0 } }

    var body: some View { Text(facts.joined(separator: "   ")).note().textSelection(.enabled) }
}

struct Banner: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.mono(12)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.brand))
    }
}

/// Puts views next to each other, and goes on below when there's no room left.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func places(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var (x, y, height) = (CGFloat(0), CGFloat(0), CGFloat(0))
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { (x, y, height) = (0, y + height + spacing, 0) }
            defer { (x, height) = (x + size.width + spacing, max(height, size.height)) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
