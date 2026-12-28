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
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(draft.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(draft.company).font(.title3).foregroundStyle(.secondary)
                }
                HStack(spacing: 16) {
                    if let progress = draft.progress { ProgressLabel(progress: progress, attention: draft.attention) }
                    JobFactsLine([draft.place, draft.pay])
                }
                HStack(spacing: 8) {
                    if let file = draft.resume { ResumeButton(store: store, name: "Open Resume", file: file) }
                    OutsideButton("Open Form", draft.formUrl)
                    OutsideButton("View Posting", draft.url)
                }
            }
            .padding(20)
            Divider()
            ScrollView { content.padding(20).frame(maxWidth: .infinity, alignment: .leading) }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let problem = work.problem { ProblemText(text: problem) }
                buttons
            }
            .padding(16)
        }
        .frame(width: 720).frame(minHeight: 420, idealHeight: 680, maxHeight: 820)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            if draft.progress == .checkSent {
                Banner("An agent may have sent this, but saw no confirmation. Look for a confirmation email first, then say what happened.")
            }
            if draft.needsOnlyAnAccount, let blocker = draft.blocker {
                Banner("\(blocker) If you allowed it under Accounts, an agent can make the account and sign in. You still approve the application first. Or send it yourself, and click “I Applied”.")
            } else if let blocker = draft.blocker {
                Banner("\(blocker) You have to send this one yourself: open the form, copy the answers below, and click “I Applied”.")
            }
            if let note = draft.note, note != draft.blocker { Text(note).note() }
            if draft.isEditable { ForEach(draft.missing, id: \.question, content: question) }
            ForEach(draft.answers, id: \.question) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.question).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                        if item.source == .written { Text("Written by the agent").note() }
                    }
                    if isEditing, draft.isEditable {
                        TextBox(label: item.question, text: answer(item.question, item.answer))
                    } else {
                        Copyable(text: item.answer, label: "the answer to \(item.question)", isCode: false)
                    }
                }
            }
        }
    }

    private func question(_ item: MissingAnswer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.question + (item.required ? "" : " (optional)")).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            if item.options.isEmpty {
                TextBox(label: item.question, text: answer(item.question))
            } else {
                Choices(item.question, answer(item.question), [("", "Choose")] + item.options.unique.map { ($0, $0) }).labelsHidden().fixedSize()
            }
            if let why = item.why { Text(why).note() }
        }
    }

    private func answer(_ question: String, _ current: String = "") -> Binding<String> {
        Binding { answers[question] ?? current } set: { answers[question] = $0 }
    }

    /// What else can be done is on the left, and the next step is the last one on the right.
    private var buttons: some View {
        HStack(spacing: 8) {
            if draft.isEditable {
                Button("Not Interested") { act { _ = try $0.judge($1.jobId, accept: false, by: .user) } }
                Button("Prepare Again") { act { try $0.discardDraft(job: $1.jobId) } }.help("An agent reads the form and fills it in from scratch")
                if isEditing {
                    Button("Discard Edits") { (isEditing, answers) = (false, [:]) }
                } else if !draft.answers.isEmpty {
                    Button("Edit Answers") { isEditing = true }
                }
            }
            Spacer()
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            let hasAnswersToSave = draft.isEditable && (isEditing || !draft.missing.isEmpty)
            switch draft.progress {
            case .needsYou:
                let isNext = draft.blocker != nil || !hasAnswersToSave
                if isNext, hasAnswersToSave { Button("Save Answers") { save() } }
                if draft.needsOnlyAnAccount {
                    Button("Let an Agent Sign In") { act(stays: true) { try $0.letAgentsSignIn([.init($1)]) } }
                        .help("An agent makes the account when it sends this, or uses the one it has")
                }
                let applied = Button("I Applied") { act { _ = try $0.addApplication(job: $1.jobId) } }
                if isNext { applied.buttonStyle(.borderedProminent) } else { applied }
                if !isNext { saveButton }
            case .toApprove where !isEditing:
                Button("Approve") { act { try $0.approve([.init($1)]) } }.buttonStyle(.borderedProminent)
            case .approved:
                Button("Don’t Send Yet") { act(stays: true) { _ = try $0.takeBackApproval(job: $1.jobId) } }
                if hasAnswersToSave { saveButton }
            case .checkSent:
                Button("It Wasn’t Sent") { act(stays: true) { try $0.settleSubmission(job: $1.jobId, sent: false) } }
                Button("It Was Sent") { act { try $0.settleSubmission(job: $1.jobId, sent: true) } }.buttonStyle(.borderedProminent)
            default: if hasAnswersToSave { saveButton }
            }
        }
        .disabled(work.isBusy)
    }

    private var saveButton: some View { Button("Save Answers") { save() }.buttonStyle(.borderedProminent) }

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
