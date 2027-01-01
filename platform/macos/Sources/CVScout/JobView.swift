import CVScoutCore
import SwiftUI

/// One job with its description, and what can be done about it.
struct JobView: View {
    private struct Shown: Sendable, Equatable {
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
            VStack(alignment: .leading, spacing: 16) {
                if let problem = live.problem { ProblemText(text: problem) }
                if let shown = live.value {
                    head(shown.job)
                    if let problem = work.problem { ProblemText(text: problem) }
                    notes(shown.job)
                    Steps(store: store, job: shown.job, resume: shown.resume, screening: shown.screening, isNarrow: isNarrow)
                    Divider()
                    Text(shown.job.description ?? missing(shown.job)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: 900, alignment: .leading)
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading).steppedWhileResizing()
        }
        .task {
            await live.follow(store) { [id] db in
                let resume = try store.resume(db, forJob: id)
                return Shown(job: try store.job(db, id), resume: resume, screening: try resume.flatMap { try store.screening(db, ofResume: $0.id) })
            }
        }
    }

    @ViewBuilder private func head(_ job: Job) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(job.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            Text(job.company).font(.title3).foregroundStyle(.secondary)
            JobFactsLine([
                job.place, job.pay ?? "Pay not stated", job.postedAt.map { "Posted \(day($0))" }, job.sourceName.map { "From \($0)" },
            ])
            .padding(.top, 4)
        }
        FlowRow {
            Button("Open Application") {
                if let url = webLink(job.applyUrl ?? job.url) { NSWorkspace.shared.open(url) }
                hasOpenedForm = true
            }
            .stressed(!hasOpenedForm || job.applicationId != nil)
            if job.applicationId != nil {
                Label("Applied", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary).frame(minHeight: 22)
            } else {
                Button("I Applied") { act { _ = try $0.addApplication(job: job.id) } }.stressed(hasOpenedForm)
                if job.status != .accepted { Button("Interested") { act { _ = try $0.judge(job.id, accept: true, by: .user) } } }
                if job.status != .rejected { Button("Not Interested") { act { _ = try $0.judge(job.id, accept: false, by: .user) } } }
            }
            if let form = job.applyUrl, form != job.url { OutsideButton("View Posting", job.url) }
        }
        .disabled(work.isBusy)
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

/// A job's fit and, unless it was turned down, how far its resume and application are. Once it was applied to, the resume that was sent.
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
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                step("Fit") {
                    HStack(spacing: 10) {
                        Choices("Fit", fit, (job.fit == 0 ? [0] : []).map { ($0, fitNames[$0]) } + [5, 4, 3, 2, 1].map { ($0, fitNames[$0]) })
                            .labelsHidden().fixedSize()
                        if !isNarrow { FitTrack(fit: job.fit) }
                    }
                    let reason = job.fitBy == .user ? "Rated by you" : job.fitReason
                    if let reason { Text(reason).note() }
                }
                if job.applicationId != nil {
                    Divider()
                    step("Resume") {
                        if let file = job.sentResume {
                            ResumeButton(store: store, name: "View Resume", file: file)
                        } else {
                            Text("None was recorded. You can pick the one you sent on the Applications page, under Details.").note()
                        }
                    }
                } else if job.status != .rejected {
                    Divider()
                    step("Resume") {
                        resumeState
                        if isAsking { request }
                    }
                    if resume?.state == .ready {
                        Divider()
                        step("Screening") { screeningState }
                    }
                    Divider()
                    step("Application") {
                        if let progress = job.progress, [.needsYou, .toApprove, .approved, .sending, .checkSent].contains(progress) {
                            HStack(spacing: 12) {
                                ProgressLabel(progress: progress, attention: job.attention)
                                Button("Review…") { look() }
                            }
                        } else {
                            Text("Not started").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(work.isBusy)
        .sheet(item: $opened) { DraftSheet(store: store, draft: $0) }
        if let problem = work.problem { ProblemText(text: problem) }
    }

    private func step(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
        return layout {
            Text(name).foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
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
                if let file = resume?.file { ResumeButton(store: store, name: "Open Resume", file: file) }
                if !isAsking { Button("Ask for Changes…") { isAsking = true } }
            }
        case .waiting: Text("Being checked and laid out").note()
        case .failed: Text("An agent will try again. \(resume?.problems.joined(separator: ". ") ?? "")").note()
        case .sentBack: Text("An agent will change it. You asked: \(resume?.feedback ?? "")").note()
        case nil: Text("Not made yet").foregroundStyle(.secondary)
        }
    }

    /// What an agent said that the employer's software would.
    @ViewBuilder private var screeningState: some View {
        if let resume, let screening {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if job.progress == .decideResume { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).accessibilityHidden(true) }
                Text(verdict(screening)).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(screening.reasons, id: \.self) { Text($0).note().textSelection(.enabled) }
            HStack(spacing: 8) {
                if job.progress == .needsRewrite || job.progress == .decideResume {
                    Button("Use It Anyway") { overrule(resume) }.help("Go on to the application with this resume")
                }
                if !screening.requirements.isEmpty {
                    Button(showsRequirements ? "Hide Details" : "Show Details") { showsRequirements.toggle() }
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
                    Image(systemName: icon).fontWeight(.semibold).frame(width: 14)
                        .foregroundStyle(item.shown == .yes ? Color.green : item.shown == .weakly ? .orange : .red).help(name).accessibilityLabel(name)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.requirement + (item.required ? "" : " (nice to have)")).fixedSize(horizontal: false, vertical: true)
                        if let line = item.line { Text("“\(line)”").note() }
                    }
                }
            }
            if !screening.changes.isEmpty {
                Text("What Would Help").font(.headline).padding(.top, 4)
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
                Button("Send Back") {
                    Task {
                        guard await work.run({ [store, job, feedback] in try store.sendBackResume(job: job.id, feedback: feedback) }) != nil else { return }
                        (isAsking, feedback) = (false, "")
                    }
                }
                .disabled(feedback.isEmpty)
                Button("Cancel") { isAsking = false }
            }
        }
        .frame(maxWidth: 520)
    }

    private func look() { Task { opened = await work.run { [store, job] in try store.draft(forJob: job.id) } } }
}

/// Short facts next to each other.
struct JobFactsLine: View {
    let facts: [String]

    init(_ facts: [String?]) { self.facts = facts.compactMap { $0 } }

    var body: some View { Text(facts.joined(separator: " · ")).note().textSelection(.enabled) }
}

extension View {
    /// The one button that stands out, because it's most likely the next step.
    @ViewBuilder fileprivate func stressed(_ isStressed: Bool) -> some View {
        if isStressed { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
    }
}

/// Puts views next to each other, and goes on below when there's no room left.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    /// Their sizes don't depend on the room, and asking a button for its size takes long.
    func makeCache(subviews: Subviews) -> [CGSize] { subviews.map { $0.sizeThatFits(.unspecified) } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        let places = places(cache, width: proposal.width ?? .infinity)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        for (view, place) in zip(subviews, places(cache, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func places(_ sizes: [CGSize], width: CGFloat) -> [CGRect] {
        var (x, y, height) = (CGFloat(0), CGFloat(0), CGFloat(0))
        return sizes.map { size in
            if x > 0, x + size.width > width { (x, y, height) = (0, y + height + spacing, 0) }
            defer { (x, height) = (x + size.width + spacing, max(height, size.height)) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
