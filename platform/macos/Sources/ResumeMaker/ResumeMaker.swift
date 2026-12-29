import CVScoutCore
import Foundation

/// The resume maker: the code half of step 2.
///
/// An agent picks and words the lines of a resume and hands them in. This checks every line against the experience document, makes a
/// one-page PDF, and hands back the PDF or a list of what to fix. It keeps nothing of its own, so it can stop at any time.
public final class ResumeMaker: Sendable {
    /// Turns a page into a PDF.
    typealias Draw = @Sendable (Layout, ResumePage) throws -> Data

    private static let pause = Duration.seconds(2)
    /// Percent of the page that one line of text takes.
    private static let line = 1.8

    private let store: Store
    private let typesetter: any Typesetter & Sendable
    private let draw: Draw
    private let report: @Sendable (String) -> Void

    init(store: Store, typesetter: any Typesetter & Sendable, draw: @escaping Draw, report: @escaping @Sendable (String) -> Void = { _ in }) {
        (self.store, self.typesetter, self.draw, self.report) = (store, typesetter, draw, report)
    }

    /// Works until the task is cancelled.
    public func run() async {
        do { try await redrawOnce() } catch { report("Finished resumes couldn't be drawn again: \(type(of: error))") }
        var isWell = true
        while !Task.isCancelled {
            do {
                try await makeWaiting()
                isWell = true
            } catch {
                if isWell, !Task.isCancelled { report("The resume maker has to wait: \(type(of: error))") }
                isWell = false
            }
            try? await Task.sleep(for: Self.pause)
        }
    }

    /// Makes every resume that's waiting. Returns how many there were.
    @discardableResult
    func makeWaiting() async throws -> Int {
        let work = try store.resumesToMake()
        guard !work.items.isEmpty else { return 0 }
        let experience = try store.document(.experience)
        for resume in work.items {
            let made = await make(resume.content, experience)
            try Task.checkCancellation()
            do {
                try store.finishResume(resume.id, made, from: work.dataID)
            } catch is Problem {
                // It was replaced, or other data was imported, while it was being made.
            }
        }
        report("The resume maker finished \(work.items.count) \(work.items.count == 1 ? "resume" : "resumes")")
        return work.items.count
    }

    /// A PDF, or the problems to fix first.
    func make(_ content: String, _ experience: String) async -> Store.MadeResume {
        do {
            let (page, layout, pdf, found) = try await drawn(content, experience)
            var problems = found
            if layout.fill <= 100, let part = Self.unreadablePart(of: pdf, page) {
                problems.append("The PDF's text can't be read back at \"\(part.prefix(60))\". Try plainer characters there")
            }
            return problems.isEmpty ? .pdf(pdf, pageFill: layout.fill) : .problems(problems)
        } catch let problem as Experience.Unreadable {
            return .problems(["\(problem.message). The user has to fix this, not the resume"])
        } catch let problem as DecodingError {
            return .problems(["The resume isn't laid out as it should be: \(Self.words(for: problem))"])
        } catch {
            report("A resume couldn't be made: \(type(of: error))")
            return .problems(["The resume maker failed on this one. CV Scout's log has the details"])
        }
    }

    private static func words(for error: DecodingError) -> String {
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map { $0.intValue.map { "number \($0 + 1)" } ?? $0.stringValue }.joined(separator: ", ").orNil ?? "the resume"
        }
        return switch error {
        case .keyNotFound(let key, let context): "\"\(key.stringValue)\" is missing in \(path(context))"
        case .typeMismatch(_, let context), .valueNotFound(_, let context): "\(path(context)) has the wrong kind of value"
        case .dataCorrupted: "it isn't valid JSON"
        @unknown default: "it can't be read"
        }
    }

    /// The page, its PDF, and what is wrong with what the agent wrote.
    private func drawn(_ content: String, _ experience: String) async throws -> (ResumePage, Layout, Data, [String]) {
        let content = try JSONDecoder().decode(Content.self, from: Data(content.utf8))
        let checks = Checks(try Experience(experience))
        var (page, problems) = checks.check(content)
        for place in page.projects.indices where !page.projects[place].link.isEmpty {
            // An employer couldn't open it, so it's named without its link.
            if await !store.isPublic(page.projects[place].link) { page.projects[place].link = "" }
        }
        let layout = Layout(page, typesetter)
        problems += Self.problems(layout, hasMoreToTell: checks.hasMoreToTell(than: content))
        return (page, layout, try draw(layout, page), problems)
    }

    // MARK: - Drawing again

    /// Resumes made before 2026-12-29 have nothing between a title and its dates, so some software gives the dates in the wrong place.
    /// This draws the ones that can still be sent again, once. The words and the look stay the same, so no approval or screening ends.
    func redrawOnce() async throws {
        let mark = store.folders.resumes.appending(path: ".dates-next-to-titles")
        guard !FileManager.default.fileExists(atPath: mark.path) else { return }
        let work = try store.finishedResumes()
        let experience = try store.document(.experience)
        var redrawn = 0
        for resume in work.items {
            try Task.checkCancellation()
            guard let file = resume.file, let old = try? ResumeText.ofOnlyPage(Data(contentsOf: store.resumeFile(file))),
                let (page, layout, pdf, _) = try? await drawn(resume.content, experience), layout.fill <= 100,
                let new = ResumeText.ofOnlyPage(pdf), Self.unreadablePart(of: new, page) == nil,
                // The experience document may have changed since. The user approved the old words.
                Self.letters(old).sorted() == Self.letters(new).sorted()
            else { continue }
            if (try? store.redrawResume(resume.id, pdf, from: work.dataID)) != nil { redrawn += 1 }
        }
        try FileManager.default.createDirectory(at: store.folders.resumes, withIntermediateDirectories: true)
        try Data().write(to: mark)
        if !work.items.isEmpty { report("The resume maker drew \(redrawn) of \(work.items.count) finished resumes again") }
    }

    private static func problems(_ layout: Layout, hasMoreToTell: Bool) -> [String] {
        let fill = layout.fill
        if fill > 100 {
            let lines = max(1, Int((Double(fill - 100) / line).rounded(.up)))
            return ["It needs \(fill)% of a page. Shorten or drop about \(lines) of the least relevant lines until it fits on one"]
        }
        if fill < Layout.full, hasMoreToTell {
            return [
                "It fills only \(fill)% of the page, and has to fill \(Layout.full)% or more. There is room for about"
                    + " \(Int(Double(100 - fill) / line)) more lines of text. Add the most impressive things from the experience document that"
                    + " aren't on it yet"
            ]
        }
        return []
    }

    // MARK: - Reading it back

    /// The first part that hiring software wouldn't get out of the PDF, or not in its place.
    private static func unreadablePart(of pdf: Data, _ page: ResumePage) -> String? {
        guard let text = ResumeText.ofOnlyPage(pdf) else { return page.contact["Name"] ?? "" }
        return unreadablePart(of: text, page)
    }

    static func unreadablePart(of text: String, _ page: ResumePage) -> String? {
        var expected = [page.contact["Name"], page.contact["Phone"], page.contact["Email"], page.summary].compactMap { $0 }
        for (title, entries) in [("Experience", page.experience), ("Projects", page.projects)] where !entries.isEmpty {
            expected.append(title)
            for entry in entries { expected += [heading(entry)] + entry.bullets }
        }
        expected += ["Skills"] + page.skills.map(\.items)
        if !page.education.isEmpty { expected += ["Education"] + page.education.map(heading) }
        // Line breaks and spacing differ between readers, so compare letters and digits only.
        let all = letters(text)
        var rest = all[...]
        for part in expected {
            let wanted = letters(part)
            if wanted.isEmpty { continue }
            guard let found = rest.range(of: wanted) else { return part }
            rest = rest[found.upperBound...]
        }
        return nil
    }

    /// Everything on an entry's first line. The dates have to come right after the title, or they could be taken for another job's.
    private static func heading(_ entry: ResumePage.Entry) -> String {
        [entry.name, entry.title, Layout.short(entry.link), entry.dates].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static let notALetter = Pattern(#"[\W_]+"#, exact: true)

    private static func letters(_ text: String) -> String {
        notALetter.replaced(in: text.precomposedStringWithCanonicalMapping.lowercased(), with: "")
    }
}
