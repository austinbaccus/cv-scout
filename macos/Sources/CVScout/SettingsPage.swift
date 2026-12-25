import CVScoutCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsPage: View {
    let store: Store
    @State private var use: StorageUse?
    @State private var reading = Action()

    var body: some View {
        ScrollingPage {
            AllData(store: store) { await read() }
            if let problem = reading.problem { ProblemText(text: problem) }
            if let use { Storage(store: store, use: use) { await read() } }
            Text("CV Scout \(AppVersion.current)").note()
        }
        .task { await read() }
    }

    private func read() async {
        if let new = await reading.run({ [store] in try store.storageUse() }) { use = new }
    }
}

/// Saves everything as one file, and replaces everything with such a file.
private struct AllData: View {
    private struct Picked: Identifiable {
        let id = UUID()
        let file: URL
        let inside: DataFileContents
        let here: Stats
    }

    let store: Store
    let changed: () async -> Void
    @State private var work = Action()
    @State private var picked: Picked?
    @State private var done = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Heading("All your data")
            Text(
                """
                One file with your jobs, applications, sources, documents, answers, preferences and resumes. Use it to bring everything \
                over from the portable version, to move to another Mac, or to keep a copy. It has personal details, so keep it to yourself.
                """
            ).note()
            HStack(spacing: 8) {
                Button("Export everything") { export() }.buttonStyle(.scout)
                Button("Import") { pick() }.buttonStyle(.scout)
                Text(work.isBusy ? "Working…" : done).note()
            }
            .disabled(work.isBusy)
            if let problem = work.problem, picked == nil { ProblemText(text: problem) }
        }
        .panel()
        .sheet(item: $picked) { picked in confirmation(picked).interactiveDismissDisabled(work.isBusy) }
    }

    private func confirmation(_ picked: Picked) -> some View {
        Question("Replace everything?") {
            Text("The file has \(summary(picked.inside.applications, picked.inside.jobs, picked.inside.sources)), exported on \(picked.inside.exportedAt.formatted()).")
            Text(
                """
                It replaces everything here: \(summary(picked.here.applications, picked.here.jobs.read, picked.here.sources.total)), and your \
                documents, answers and preferences. You can't undo it, so export first if you want to keep any of that.
                """)
            Text("Don't do this while an agent is working. Applications you approved but that weren't sent have to be approved again.").note()
            if let problem = work.problem { ProblemText(text: problem) }
            HStack(spacing: 8) {
                Button(work.isBusy ? "Importing…" : "Replace everything") { load(picked.file) }.buttonStyle(.scoutDanger)
                Button("Cancel") { self.picked = nil }.buttonStyle(.scout).keyboardShortcut(.cancelAction)
            }
            .disabled(work.isBusy)
        }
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

    private func load(_ file: URL) {
        Task {
            guard await work.run({ [store] in try store.importEverything(from: file) }) != nil else { return }
            Log.write("Everything was imported from a file")
            picked = nil
            done = "Imported"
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
        VStack(alignment: .leading, spacing: 20) {
            Heading("Storage")
            Facts([
                ("Database", fileSize(use.databaseBytes)), ("All resumes", fileSize(use.resumesBytes)),
                ("Old resumes", "\(use.oldResumes.formatted()) · \(fileSize(use.oldResumesBytes))"),
                ("Old job descriptions", "\(use.oldDescriptions.formatted()) · \(fileSize(use.oldDescriptionsBytes))"),
            ])
            Text(
                """
                Old resumes are those a newer version replaced. Resumes and descriptions of jobs you didn't apply to are old \
                \(Store.keepDays) days after the posting closed, or after a job you rejected was last seen.
                """
            ).note()
            HStack(spacing: 8) {
                Button("Clear old files") { isAsking = true }.buttonStyle(.scout).disabled(isEmpty)
                Text(status(isEmpty)).note()
            }
        }
        .panel()
        .sheet(isPresented: $isAsking) {
            Question("Clear old files?") {
                Text("This deletes \(count(use.oldResumes, "old resume")) and \(count(use.oldDescriptions, "old job description")). You can't undo it.")
                Text("Your applications, the resumes sent with them, your documents and your saved answers stay.").note()
                if let problem = work.problem { ProblemText(text: problem) }
                HStack(spacing: 8) {
                    Button("Clear old files") { clear() }.buttonStyle(.scoutDanger)
                    Button("Keep them") { isAsking = false }.buttonStyle(.scout).keyboardShortcut(.cancelAction)
                }
                .disabled(work.isBusy)
            }
        }
    }

    private func status(_ isEmpty: Bool) -> String {
        guard let cleared else { return isEmpty ? "There is nothing to clear" : "" }
        return "Cleared \(count(cleared.resumes, "resume")) (\(fileSize(cleared.resumesBytes))) and \(count(cleared.descriptions, "job description"))"
    }

    private func clear() {
        Task {
            guard let result = await work.run({ [store] in try store.clearOldFiles() }) else { return }
            cleared = result
            isAsking = false
            await changed()
        }
    }
}

/// What a dialog looks like.
struct Question<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) { (self.title, self.content) = (title, content()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Heading(title)
            content.fixedSize(horizontal: false, vertical: true)
        }
        .font(.mono()).foregroundStyle(Color.ink)
        .padding(24).frame(width: 520, alignment: .leading).background(Color.page)
    }
}
