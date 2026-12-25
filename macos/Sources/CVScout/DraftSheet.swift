import CVScoutCore
import SwiftUI

/// One prepared application: what will be sent, what is missing, and what the user can do about it.
///
/// It stays as it was when it opened, until the user changes it here. So an approval is always for what is on the screen: if an agent
/// changed it in the meantime, the store refuses.
struct DraftSheet: View {
    let store: Store
    @State private var draft: Draft
    @State private var answers: [String: String] = [:]
    @State private var isEditing = false
    @State private var work = Action()
    @Environment(\.dismiss) private var dismiss

    init(store: Store, draft: Draft) { (self.store, _draft) = (store, State(initialValue: draft)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Heading(draft.company)
                Text(draft.title)
                HStack(spacing: 16) {
                    if let progress = draft.progress { ProgressLabel(progress: progress) }
                    JobFactsLine([draft.place, draft.pay])
                }
                HStack(spacing: 8) {
                    if let file = draft.resume { ResumeButton(store: store, name: "Open resume", file: file) }
                    OutsideButton("Open form", draft.formUrl)
                    OutsideButton("View posting", draft.url)
                }
                .buttonStyle(.small)
            }
            .padding(24)
            Rectangle().fill(Color.hairline).frame(height: 1)
            ScrollView { content.padding(24).frame(maxWidth: .infinity, alignment: .leading) }
            Rectangle().fill(Color.hairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 12) {
                if let problem = work.problem { ProblemText(text: problem) }
                buttons
            }
            .padding(16)
        }
        .font(.mono()).foregroundStyle(Color.ink).background(Color.page)
        .frame(width: 720).frame(minHeight: 420, idealHeight: 680, maxHeight: 820)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            if draft.progress == .checkSent {
                Banner("An agent may have sent this, but saw no confirmation. Look for a confirmation email first, then say what happened.")
            }
            if let blocker = draft.blocker {
                Banner("\(blocker) You have to send this one yourself: open the form, copy the answers below, and press “I applied”.")
            }
            if let note = draft.note, note != draft.blocker { Text(note).note() }
            if draft.isEditable { ForEach(draft.missing, id: \.question, content: question) }
            ForEach(draft.answers, id: \.question) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.question + (item.source == .written ? " · Written by the agent" : "")).note()
                    if isEditing, draft.isEditable {
                        TextBox(label: item.question, text: answer(item.question, item.answer))
                    } else {
                        Copyable(text: item.answer, label: "the answer to \(item.question)")
                    }
                }
            }
        }
    }

    private func question(_ item: MissingAnswer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.question + (item.required ? "" : " (optional)")).fixedSize(horizontal: false, vertical: true)
            if item.options.isEmpty {
                TextBox(label: item.question, text: answer(item.question))
            } else {
                ScoutPicker(item.question, answer(item.question), [("", "Choose")] + item.options.unique().map { ($0, $0) })
            }
            if let why = item.why { Text(why).note() }
        }
    }

    private func answer(_ question: String, _ current: String = "") -> Binding<String> {
        Binding { answers[question] ?? current } set: { answers[question] = $0 }
    }

    private var buttons: some View {
        FlowRow {
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            if draft.isEditable, isEditing || !draft.missing.isEmpty {
                Button("Save answers") { save() }.buttonStyle(.scoutPrimary)
            }
            if draft.isEditable {
                if isEditing {
                    Button("Cancel") { (isEditing, answers) = (false, [:]) }
                } else if !draft.answers.isEmpty {
                    Button("Edit answers") { isEditing = true }
                }
                Button("Prepare again") { act { try $0.discardDraft(job: $1.jobId) } }.help("An agent reads the form and fills it in from scratch")
                Button("Not interested") { act { _ = try $0.judge($1.jobId, accept: false, by: .user) } }
            }
            switch draft.progress {
            case .needsYou:
                Button("I applied") { act { _ = try $0.addApplication(job: $1.jobId) } }
                    .buttonStyle(ScoutButtonStyle(kind: draft.blocker == nil ? .secondary : .primary))
            case .toApprove where !isEditing:
                Button("Approve") { act { try $0.approve([.init($1)]) } }.buttonStyle(.scoutPrimary)
            case .approved:
                Button("Don't send it yet") { act(stays: true) { _ = try $0.takeBackApproval(job: $1.jobId) } }
            case .checkSent:
                Button("It wasn't sent") { act(stays: true) { try $0.settleSubmission(job: $1.jobId, sent: false) } }
                Button("It was sent") { act { try $0.settleSubmission(job: $1.jobId, sent: true) } }.buttonStyle(.scoutPrimary)
            default: EmptyView()
            }
        }
        .buttonStyle(.scout).disabled(work.isBusy)
    }

    private func save() {
        // Questions that were left empty are handed in too: optional ones are then skipped.
        var given = answers
        for item in draft.missing where given[item.question] == nil { given[item.question] = "" }
        Task {
            let changed = await work.run { [store, draft, given] in try store.answerDraft(job: draft.jobId, version: draft.version, answers: given) }
            if let changed { (draft, answers, isEditing) = (changed, [:], false) }
        }
    }

    private func act(stays: Bool = false, _ change: @escaping @Sendable (Store, Draft) throws -> Void) {
        Task {
            guard await work.run({ [store, draft] in try change(store, draft) }) != nil else { return }
            guard stays, let new = await work.run({ [store, draft] in try store.draft(forJob: draft.jobId) }) else { return dismiss() }
            draft = new
        }
    }
}
