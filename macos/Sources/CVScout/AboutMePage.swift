import CVScoutCore
import SwiftUI
import UniformTypeIdentifiers

/// What a new user pastes into their agent.
let setUpPrompt = #"Call get_instructions("set-up") on the cv-scout MCP server and follow what it returns."#

struct AboutMePage: View {
    let store: Store
    @State private var profile = Live<Profile>()

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if let problem = profile.problem {
                    ProblemText(text: problem).padding(24)
                } else if let profile = profile.value {
                    Preferences(store: store, saved: profile)
                }
            }
            .frame(minWidth: 320, idealWidth: 420, maxWidth: 500, maxHeight: .infinity)
            Rectangle().fill(Color.hairline).frame(width: 1)
            Documents(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await profile.follow(store) { db in try store.profile(db) } }
    }
}

// MARK: - What the user is looking for

private struct Preferences: View {
    let store: Store
    let saved: Profile
    @State private var form: ProfileForm
    @State private var work = Action()
    @State private var isDone = false

    init(store: Store, saved: Profile) {
        (self.store, self.saved) = (store, saved)
        _form = State(initialValue: ProfileForm(saved))
    }

    var body: some View {
        let isChanged = form != ProfileForm(saved)
        VStack(spacing: 0) {
            ScrollView { VStack(spacing: 0) { parts } }
            Rectangle().fill(Color.hairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 12) {
                if let problem = work.problem { ProblemText(text: problem) }
                HStack {
                    Text(isChanged ? "Not saved yet" : isDone ? "Saved" : "").note()
                    Spacer()
                    Button("Save") { save() }.buttonStyle(.scoutPrimary).keyboardShortcut("s").disabled(!isChanged || work.isBusy)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        // An agent or an import can change it too. What the user is typing stays.
        .onChange(of: saved) { old, new in if form == ProfileForm(old) { form = ProfileForm(new) } }
    }

    @ViewBuilder private var parts: some View {
        part("Job titles") {
            box("One per line", $form.jobTitles)
            Text("The finder keeps postings whose title has all the words of one of these. Leave it empty for software and AI engineering jobs.").note()
        }
        part("Companies") {
            Toggle("Add companies that have a matching job", isOn: $form.findCompanies)
            Text(
                form.findCompanies
                    ? "The finder looks through thousands of company job boards and adds those that fit to your sources."
                    : "Only the sites on your Sources page are read."
            ).note()
            box("Industries you like most, one per line", $form.industries)
            Text("Their jobs come earlier. Set a site’s industry on the Sources page.").note()
        }
        part("Pay") {
            HStack(spacing: 16) {
                ScoutField("Lowest per year, $", text: $form.payMin)
                ScoutField("Highest per year, $", text: $form.payMax)
            }
            Text("Jobs that pay less than the lowest are rejected.").note()
            ScoutField("Desired salary on forms, $", text: $form.desiredSalary)
            Text("Used when a posting gives no range. Otherwise the answer is the middle of the range.").note()
        }
        part("Where") {
            HStack(spacing: 24) { ForEach(Workplace.allCases, id: \.self) { Toggle($0.name, isOn: isWanted($0)) } }
            VStack(alignment: .leading, spacing: 8) {
                Text("Preferred places").microLabel()
                if !form.places.isEmpty { FlowRow { ForEach(form.places, id: \.self, content: place) } }
                HStack(spacing: 8) {
                    TextField("Add a place", text: $form.newPlace, prompt: Text("City, state")).textFieldStyle(.plain).labelsHidden().fieldFrame()
                        .onSubmit { form.addPlace() }
                    Button("Add") { form.addPlace() }.buttonStyle(.scout).disabled(form.newPlace.isEmpty)
                }
            }
            Toggle("Rank remote jobs as preferred", isOn: $form.preferRemote)
            Toggle("Accept jobs anywhere in the US", isOn: $form.anywhereInUs)
            Text(
                form.anywhereInUs
                    ? "Preferred places come first in the queue. The rest of the US still counts."
                    : "On-site and hybrid jobs outside your preferred places are rejected."
            ).note()
        }
        part("Years of experience asked for") {
            HStack(spacing: 16) {
                ScoutField("From", text: $form.yearsMin)
                ScoutField("To", text: $form.yearsMax)
            }
        }
        part("Anything else") {
            TextBox(label: "Notes for the agents", text: $form.notes, lines: 4...12)
            Text("Agents read this when they review jobs. For example: no crypto companies.").note()
        }
    }

    private func part(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Heading(title)
            content()
        }
        .toggleStyle(.checkbox).font(.mono())
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hairline).frame(height: 1) }
    }

    private func box(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).microLabel()
            TextBox(label: label, text: text, lines: 3...12)
        }
    }

    private func place(_ name: String) -> some View {
        HStack(spacing: 6) {
            Text(name).font(.mono(12))
            Button { form.removePlace(name) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("Remove \(name)")
        }
        .padding(.horizontal, 10).frame(height: 27).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.borderSoft))
    }

    private func isWanted(_ workplace: Workplace) -> Binding<Bool> {
        Binding { form.workplaces.contains(workplace) } set: { isOn in
            if isOn { form.workplaces.insert(workplace) } else { form.workplaces.remove(workplace) }
        }
    }

    private func save() {
        Task {
            // The form starts again from what was saved, because that's tidied up.
            guard let new = await work.run({ [store, form] in try store.saveProfile(form.profile()) }) else { return }
            (form, isDone) = (ProfileForm(new), true)
        }
    }
}

// MARK: - Documents

private struct Documents: View {
    /// nil when it isn't written yet.
    private struct Written: Sendable { let blocks: [MarkdownBlock]? }

    let store: Store
    @State private var document = PersonalDocument.experience
    @State private var live = Live<Written>()
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let head = width < 620 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            head {
                Tabs("Which document", $document, PersonalDocument.allCases.map { ($0, name($0)) })
                if width >= 620 { Spacer(minLength: 0) }
                ProfileTransfer(store: store)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            Rectangle().fill(Color.hairline).frame(height: 1)
            if let problem = live.problem { ProblemText(text: problem).padding(24) }
            if let written = live.value {
                if let blocks = written.blocks {
                    MarkdownView(blocks: blocks, note: "To change this, tell your agent. For example: “In cv-scout, \(example).”").id(document)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("This isn’t written yet. Your agent writes it with you: it asks for your resumes and a few answers. Paste this into it:")
                            .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                        Copyable(text: setUpPrompt, label: "set-up prompt")
                    }
                    .padding(24).frame(maxWidth: 800, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: document) {
            let live = Live<Written>()
            self.live = live
            await live.follow(store) { [document] db in
                Written(blocks: try store.missingDocuments(db).contains(document) ? nil : MarkdownBlock.blocks(store.text(db, of: document)))
            }
        }
    }

    private func name(_ document: PersonalDocument) -> String {
        switch document {
        case .experience: "Experience"
        case .applicationAnswers: "Form answers"
        case .relevantJobs: "Relevant jobs"
        }
    }

    private var example: String {
        switch document {
        case .experience: "add my new certificate to my experience"
        case .applicationAnswers: "change my form answers: I can start two weeks after an offer"
        case .relevantJobs: "change the jobs I want: no night shifts"
        }
    }
}

private struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    let note: String

    var body: some View {
        ScrollView {
            // Lazy, because the experience can be hundreds of lines.
            LazyVStack(alignment: .leading, spacing: 12) {
                Text(note).note()
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in view(block) }
            }
            .lineSpacing(5).textSelection(.enabled).tint(.brandInk)
            .padding(24).frame(maxWidth: 1000, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            if level < 3 {
                Heading(String(rich(text).characters), size: level == 1 ? 24 : 20).padding(.top, level == 1 ? 8 : 24)
            } else {
                Text(rich(text)).font(.mono(14, weight: .bold)).padding(.top, 12).accessibilityAddTraits(.isHeader)
            }
        case .paragraph(let text): Text(rich(text))
        case .item(let marker, let depth, let text):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(marker).foregroundStyle(Color.brandInk)
                Text(rich(text))
            }
            .padding(.leading, CGFloat(depth) * 24)
        case .quote(let text):
            Text(rich(text)).foregroundStyle(Color.muted).padding(.leading, 14)
                .overlay(alignment: .leading) { Rectangle().fill(Color.brand).frame(width: 2) }
        case .table(let header, let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 24, verticalSpacing: 8) {
                GridRow { ForEach(header.indices, id: \.self) { Text(rich(header[$0])).foregroundStyle(Color.mutedSoft) } }
                ForEach(rows.indices, id: \.self) { row in
                    Rectangle().fill(Color.hairline).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    GridRow { ForEach(rows[row].indices, id: \.self) { Text(rich(rows[row][$0])) } }
                }
            }
        case .code(let text):
            Text(text).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.rowHover, in: RoundedRectangle(cornerRadius: 6))
        case .line: Rectangle().fill(Color.hairline).frame(height: 1)
        }
    }

    /// Bold words, links and code. Links between documents lead nowhere here, so they're only text.
    private func rich(_ text: String) -> AttributedString {
        guard var rich = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(text)
        }
        for run in rich.runs where run.link != nil && webLink(run.link!.absoluteString) == nil { rich[run.range].link = nil }
        return rich
    }
}

// MARK: - Import and export

/// Saves the whole profile as one file, and reads one back.
private struct ProfileTransfer: View {
    private struct Picked: Identifiable {
        let id = UUID()
        let file: ProfileFile
    }

    let store: Store
    @State private var work = Action()
    @State private var picked: Picked?
    @State private var parts: Set<ProfileFile.Part> = []
    @State private var done = ""

    var body: some View {
        HStack(spacing: 8) {
            Text(work.problem ?? done).font(.mono(12)).foregroundStyle(work.problem == nil ? Color.muted : .danger).lineLimit(2)
            Button("Import") { pick() }
            Button("Export") { export() }.help("Save your experience, form answers and job preferences as one file")
        }
        .buttonStyle(.small).disabled(work.isBusy)
        .sheet(item: $picked) { confirmation($0.file) }
    }

    private func confirmation(_ file: ProfileFile) -> some View {
        Question("Import profile") {
            Text((file.exportedAt.map { "Exported on \(day($0)). " } ?? "") + "Choose what to take from it.")
            ForEach(file.parts, id: \.self) { part in
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(name(part), isOn: isWanted(part)).toggleStyle(.checkbox)
                    Text(effect(part)).note()
                }
            }
            Text("Your agent can bring back an earlier version of a document, but not the old settings. Export first if you may want them again.").note()
            if let problem = work.problem { ProblemText(text: problem) }
            HStack(spacing: 8) {
                Button("Import") { load(file) }.buttonStyle(.scoutPrimary).disabled(parts.isEmpty)
                Button("Cancel") { picked = nil }.buttonStyle(.scout).keyboardShortcut(.cancelAction)
            }
            .disabled(work.isBusy)
        }
    }

    private func isWanted(_ part: ProfileFile.Part) -> Binding<Bool> {
        Binding { parts.contains(part) } set: { isOn in if isOn { parts.insert(part) } else { parts.remove(part) } }
    }

    private func name(_ part: ProfileFile.Part) -> String {
        switch part {
        case .experience: "Experience"
        case .formAnswers: "Common answers for forms"
        case .jobPreferences: "Job preferences"
        }
    }

    private func effect(_ part: ProfileFile.Part) -> String {
        switch part {
        case .experience: "Replaces your experience."
        case .formAnswers: "Replaces your form answers. Answers you gave on applications are added to the ones here."
        case .jobPreferences: "Replaces the jobs you want, with the pay, places and other settings on this page. The finder then uses them."
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        done = ""
        Task {
            guard let file = await work.run({ try ProfileFile(reading: Data(contentsOf: url)) }) else { return }
            parts = Set(file.parts)
            picked = Picked(file: file)
        }
    }

    private func load(_ file: ProfileFile) {
        Task {
            guard await work.run({ [store, parts] in try store.importProfile(file, parts: parts) }) != nil else { return }
            (picked, done) = (nil, "Imported")
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "cv-scout-profile.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        done = ""
        Task {
            if await work.run({ [store] in try store.exportProfile().write(to: url, options: .atomic) }) != nil { done = "Exported" }
        }
    }
}
