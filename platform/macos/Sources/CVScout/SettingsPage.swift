import AgentServer
import CVScoutCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsWindow: View {
    @Environment(AppModel.self) private var model
    @AppStorage("settingsPane") private var pane = "general"

    var body: some View {
        if case .ready(let store) = model.state {
            TabView(selection: $pane) {
                Tab("General", systemImage: "gearshape", value: "general") { GeneralSettings(store: store) }
                Tab("Data", systemImage: "externaldrive", value: "data") { DataSettings(store: store) }
            }
            .frame(width: 580)
        } else {
            Text("CV Scout can’t open its data.").padding(40)
        }
    }
}

private struct DataSettings: View {
    let store: Store
    @State private var use: StorageUse?
    @State private var reading = Action()

    var body: some View {
        Form {
            AllData(store: store) { await read() }
            if let problem = reading.problem { ProblemText(text: problem) }
            if let use { Storage(store: store, use: use) { await read() } }
        }
        .formStyle(.grouped).frame(height: 480)
        .task { await read() }
    }

    private func read() async {
        if let new = await reading.run({ [store] in try store.storageUse() }) { use = new }
    }
}

/// Who can connect, and how often the finder looks.
private struct GeneralSettings: View {
    let store: Store
    @Environment(AppModel.self) private var model
    @State private var port = String(ServerSettings.current.port)
    @State private var isOpenToNetwork = ServerSettings.current.isOpenToNetwork
    @State private var names = ServerSettings.current.allowedHosts.sorted().joined(separator: ", ")
    @State private var hours = FinderSettings.hours
    @State private var problem: String?

    var body: some View {
        Form {
            Section("Job Finder") {
                Choices("Read each site again after", $hours, FinderSettings.choices.map { ($0, count($0, "hour")) })
            }
            Section {
                Toggle(isOn: $isOpenToNetwork) {
                    Text("Let other computers on your network connect")
                    Text("There is no password, so anyone on your network can then see and change everything here, but only you can approve applications.")
                }
                if isOpenToNetwork {
                    TextField("Extra names for this Mac", text: $names, prompt: Text("Separated by commas"))
                }
                TextField("Port", text: $port)
                LabeledContent("MCP server") { Text(state).multilineTextAlignment(.trailing) }
            } header: {
                Text("Agents")
            } footer: {
                VStack(alignment: .trailing, spacing: 8) {
                    if let problem { ProblemText(text: problem) }
                    // Not saved while typing, because the server starts again with each change.
                    Button("Apply") { save() }.disabled(!isChanged)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            Section("Email") { EmailSwitch(store: store) }
            Section { LabeledContent("Version", value: AppVersion.current) }
        }
        .formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
        .onChange(of: hours) { save() }
    }

    private var isChanged: Bool {
        let saved = ServerSettings.current
        return port != String(saved.port) || isOpenToNetwork != saved.isOpenToNetwork || names != saved.allowedHosts.sorted().joined(separator: ", ")
    }

    private var state: String {
        switch model.server {
        case .starting: "Starting…"
        case .listening(let port): "Running on port \(String(port))"
        case .failed(let problem): problem
        }
    }

    private func save() {
        guard let port = Int(port), (1024...65535).contains(port) else {
            problem = "The port has to be from 1024 to 65535"
            return
        }
        problem = nil
        let names = names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        ServerSettings.save(.init(port: port, isOpenToNetwork: isOpenToNetwork, allowedHosts: Set(names)))
        FinderSettings.hours = hours
        model.applySettings()
    }
}

/// Keeps Claude Code from sending email, for as long as the user wants.
struct EmailSwitch: View {
    private struct Status: Sendable { let isPossible, isOn: Bool }

    let store: Store
    @State private var status: Status?
    @State private var work = Action()

    var body: some View {
        Toggle(isOn: Binding { status?.isOn == true } set: { turn(on: $0) }) {
            Text("Never let agents send email")
            Text(
                status?.isPossible == false
                    ? "Claude Code hasn’t been used on this Mac yet."
                    : """
                    Takes away the Gmail tools that send, reply, forward, write drafts, delete or sort email. Agents can still read it. This adds \
                    rules to ~/.claude/settings.json, so it covers everything you do in Claude Code, also in the Code tab of Claude Desktop. It \
                    doesn’t cover Cowork, chats or other harnesses. Turn it off to take the rules out again.
                    """)
        }
        .disabled(status?.isPossible != true || work.isBusy)
        .task { await read() }
        // The file may have been changed elsewhere, also from the other place with this switch.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in Task { await read() } }
        if let problem = work.problem { ProblemText(text: problem) }
    }

    private func read() async {
        if let new = await work.run({ [store] in try Self.look(EmailGuard(store: store, claude: DataFolder.claude)) }) { status = new }
    }

    private func turn(on: Bool) {
        Task {
            let new = await work.run { [store] in
                let guardrail = try EmailGuard(store: store, claude: DataFolder.claude)
                try guardrail.turn(on: on)
                return try Self.look(guardrail)
            }
            if let new { status = new }
        }
    }

    nonisolated private static func look(_ guardrail: EmailGuard) throws -> Status {
        Status(isPossible: guardrail.isPossible, isOn: guardrail.isPossible ? try guardrail.isOn() : false)
    }
}

/// Saves everything as one file, and replaces everything with such a file.
private struct AllData: View {
    private struct Picked: Identifiable {
        let id = UUID()
        let file: URL
        let inside: DataFileContents
        let here: Stats
        var isFromPortable = false
    }

    let store: Store
    let changed: () async -> Void
    @State private var work = Action()
    @State private var picked: Picked?
    @State private var done = ""
    @State private var isPortableRunning = false
    @State private var isFetching = false

    var body: some View {
        Section("All Your Data") {
            VStack(alignment: .leading, spacing: 10) {
                Text(
                    """
                    One file with your jobs, applications, sources, documents, answers, preferences and resumes. Use it to bring everything \
                    over from the portable version, to move to another Mac, or to keep a copy. It has personal details, so keep it to yourself.
                    """
                ).note()
                HStack(spacing: 8) {
                    Button("Export Everything…") { export() }
                    Button("Import…") { pick() }
                    if work.isBusy || isFetching { ProgressView().controlSize(.small) } else { Text(done).note() }
                }
                if isPortableRunning { Button("Bring Over from the Portable Version…") { bringOver() } }
                if let problem = work.problem { ProblemText(text: problem) }
            }
            .disabled(work.isBusy || isFetching)
        }
        .task {
            while !Task.isCancelled {
                isPortableRunning = await PortableApp.isRunning()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .alert("Replace everything?", isPresented: Binding { picked != nil } set: { if !$0 { picked = nil } }, presenting: picked) { picked in
            Button("Replace Everything", role: .destructive) { load(picked) }
            Button("Cancel", role: .cancel) { discard(picked) }
        } message: { picked in
            Text(
                """
                The file has \(summary(picked.inside.applications, picked.inside.jobs, picked.inside.sources)), exported on \(picked.inside.exportedAt.formatted()).

                It replaces everything here: \(summary(picked.here.applications, picked.here.jobs.read, picked.here.sources.total)), and your \
                documents, answers and preferences. You can’t undo it, so export first if you want to keep any of that.

                Don’t do this while an agent is working. Applications you approved but that weren’t sent have to be approved again.
                """)
        }
    }

    /// The copy that was fetched has personal details, so it doesn't stay behind.
    private func discard(_ picked: Picked) {
        if picked.isFromPortable { try? FileManager.default.removeItem(at: picked.file) }
    }

    private func summary(_ applications: Int, _ jobs: Int, _ sources: Int) -> String {
        "\(count(applications, "application")), \(count(jobs, "job")) and \(count(sources, "source"))"
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "cv-scout.cvscout"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        done = ""
        Task {
            if await work.run({ [store] in try store.exportEverything(to: file) }) != nil { done = "Exported" }
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        // Files from Career Blops end in .blops.
        panel.allowedContentTypes = ["cvscout", "blops"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        done = ""
        Task {
            picked = await work.run { [store] in Picked(file: file, inside: try store.lookInside(file), here: try store.stats()) }
        }
    }

    /// The portable version keeps its data, because this only reads a copy.
    private func bringOver() {
        (done, isFetching) = ("", true)
        Task {
            defer { isFetching = false }
            do {
                let file = try await PortableApp.export()
                picked = await work.run { [store] in Picked(file: file, inside: try store.lookInside(file), here: try store.stats(), isFromPortable: true) }
                if picked == nil { try? FileManager.default.removeItem(at: file) }
            } catch {
                Log.write("The portable version's data can't be fetched", error)
                work.problem = "The portable version didn’t hand over its data. Press Export everything there, and import that file here."
            }
        }
    }

    private func load(_ picked: Picked) {
        done = ""
        Task {
            defer { discard(picked) }
            guard await work.run({ [store] in try store.importEverything(from: picked.file) }) != nil else { return }
            Log.write("Everything was imported from a file")
            done = picked.isFromPortable ? "Imported. Now quit the portable version, so your agents reach this one" : "Imported"
            await changed()
        }
    }
}

private struct Storage: View {
    let store: Store
    let use: StorageUse
    let changed: () async -> Void
    @State private var work = Action()
    @State private var isAsking = false
    @State private var cleared: Cleared?

    var body: some View {
        let isEmpty = use.oldResumes + use.oldDescriptions == 0
        Section {
            LabeledContent("Database", value: fileSize(use.databaseBytes))
            LabeledContent("All resumes", value: fileSize(use.resumesBytes))
            LabeledContent("Old resumes", value: "\(use.oldResumes.formatted()) · \(fileSize(use.oldResumesBytes))")
            LabeledContent("Old job descriptions", value: "\(use.oldDescriptions.formatted()) · \(fileSize(use.oldDescriptionsBytes))")
        } header: {
            Text("Storage")
        } footer: {
            VStack(alignment: .leading, spacing: 10) {
                Text(
                    """
                    Old resumes are those a newer version replaced. Resumes and descriptions of jobs you didn’t apply to are old \
                    \(Store.keepDays) days after the posting closed, or after a job you rejected was last seen.
                    """
                ).note()
                if let problem = work.problem { ProblemText(text: problem) }
                HStack {
                    Text(status(isEmpty)).note()
                    Spacer()
                    Button("Clear Old Files…") { isAsking = true }.disabled(isEmpty || work.isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("Clear old files?", isPresented: $isAsking) {
            Button("Clear Old Files", role: .destructive) { clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This deletes \(count(use.oldResumes, "old resume")) and \(count(use.oldDescriptions, "old job description")). You can’t undo it. \
                Your applications, the resumes sent with them, your documents and your saved answers stay.
                """)
        }
    }

    private func status(_ isEmpty: Bool) -> String {
        guard let cleared else { return isEmpty ? "There’s nothing to clear." : "" }
        return "Cleared \(count(cleared.resumes, "resume")) (\(fileSize(cleared.resumesBytes))) and \(count(cleared.descriptions, "job description"))"
    }

    private func clear() {
        Task {
            guard let result = await work.run({ [store] in try store.clearOldFiles() }) else { return }
            cleared = result
            await changed()
        }
    }
}
