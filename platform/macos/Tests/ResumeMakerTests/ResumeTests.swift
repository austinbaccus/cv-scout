import Foundation
import Testing

#if canImport(PDFKit)
import PDFKit
#endif

@testable import CVScoutCore
@testable import ResumeMaker

private let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL

/// The cases in shared/cases/resumes.json, which come from the portable version's resume maker.
private struct Cases: Decodable {
    struct Checked: Decodable { let content: Content, problems: [String], more_to_tell: Bool }
    struct Page: Decodable {
        struct Entry: Decodable { let name: String, title: String, dates: String, link: String, bullets: [String], gpa: String? }
        struct Skills: Decodable { let group: String, items: String }
        struct Resume: Decodable {
            let contact: [String: String], summary: String, experience: [Entry], projects: [Entry], skills: [Skills], education: [Entry]
        }
        let name: String, resume: Resume, fill: Int
        /// The baseline of each line, and where it starts and ends.
        let lines: [[Double]]

        var page: ResumePage {
            func entries(_ entries: [Entry]) -> [ResumePage.Entry] {
                entries.map { .init(name: $0.name, title: $0.title, dates: $0.dates, link: $0.link, bullets: $0.bullets, gpa: $0.gpa ?? "") }
            }
            return ResumePage(
                contact: resume.contact, summary: resume.summary, experience: entries(resume.experience), projects: entries(resume.projects),
                skills: resume.skills.map { .init(group: $0.group, items: $0.items) }, education: entries(resume.education))
        }
    }
    let experience: String, checked: [Checked], pages: [Page]

    static let all = try! JSONDecoder().decode(Cases.self, from: Data(contentsOf: repository.appending(path: "shared/cases/resumes.json")))
}

/// Every letter is as wide as half its size, and only the last case has lines that are too long.
private struct PretendTypesetter: Typesetter, Sendable {
    func width(_ runs: [Run], size: Double) -> Double { Double(runs.map(\.text.count).reduce(0, +)) * size / 2.2 }
    func capHeight(bold: Bool) -> Double { bold ? 0.645 : 0.658 }
    func lines(_ runs: [Run], size: Double, width: Double) -> [[Run]] {
        guard self.width(runs, size: size) > width, let run = runs.first, runs.count == 1 else { return [runs] }
        let half = run.text.index(run.text.startIndex, offsetBy: run.text.count / 2)
        return [[Run(text: String(run.text[..<half]))], [Run(text: String(run.text[half...]))]]
    }
}

struct ResumeTests {
    private let cases = Cases.all

    @Test func everyLineNeedsBacking() throws {
        let checks = Checks(try Experience(cases.experience))
        for item in cases.checked {
            #expect(checks.check(item.content).problems == item.problems, "\(item.content)")
            #expect(checks.hasMoreToTell(than: item.content) == item.more_to_tell, "\(item.content)")
        }
    }

    @Test func aDocumentBacksItsOwnLines() throws {
        let document = try Experience(cases.experience)
        let checks = Checks(document)
        var count = 0
        for entry in document.jobs + document.projects {
            for line in entry.text.split(separator: "\n") where line.hasPrefix("- ") {
                let text = Experience.plain(String(line))
                let problems = checks.check(.init(text: text, sources: [text]), called: "x", scope: "\(entry.heading)\n\(entry.text)")
                #expect(problems.isEmpty != line.contains("[CONFIRM"), "\(problems)")
                count += 1
            }
        }
        #expect(count == 7)
    }

    @Test(arguments: [
        "B.S. Computer Science", "BSN", "MBA", "Associate degree in Accounting", "Bachelor of Arts", "High school diploma",
        "Certificate in Welding", "Ph.D. History",
    ])
    func anyKindOfEducationCounts(title: String) throws {
        let document = try Experience(cases.experience.replacing("B.S. Computer Science", with: title))
        #expect(document.education.map(\.title) == [title] && document.education[0].dates == "2018 – 2022")
    }

    @Test(arguments: ["Teaching Assistant", "Associate Editor", "Master Scheduler"])
    func aJobAtASchoolIsNotADegree(title: String) throws {
        let document = try Experience(cases.experience.replacing("B.S. Computer Science", with: title))
        #expect(document.education.isEmpty && document.jobs.map(\.name) == ["Acme", "Beta", "State University"])
    }

    @Test func theDocumentIsReadWhole() throws {
        let document = try Experience(cases.experience.replacing("\n", with: "\r\n"))
        #expect(document.contact["Email"] == "sam@example.com" && document.contact["Phone"] == "(555) 010-0000")
        #expect(document.projects.map(\.name) == ["Chess *bot*", "Notes"] && document.projects[0].link == "https://github.com/samdoe/chess")
        #expect(document.projects[1].text.trimmed == "- A notes app in React.")
        #expect(!document.text.contains("Never invent") && !document.text.contains("Claude"))
        #expect(throws: Experience.Unreadable.self) { try Experience(cases.experience.replacing("## Projects", with: "## Stuff")) }
    }

    @Test func linesGoWhereThePortableVersionPutsThem() {
        for item in cases.pages {
            let layout = Layout(item.page, PretendTypesetter())
            #expect(layout.fill == item.fill, "\(item.name)")
            let baselines = Set(layout.texts.map { ($0.baseline * 100).rounded() / 100 }).sorted()
            #expect(baselines.count == item.lines.count, "\(item.name)")
            for (own, line) in zip(baselines, item.lines) { #expect(abs(own - line[0]) < 0.03, "\(item.name)") }
        }
    }

    @Test func hiringSoftwareHasToGetEverythingInOrder() {
        let page = cases.pages[0].page
        let text = "Sam Doe Reno, NV | (555) 010-0000 | sam@example.com Summary \(page.summary) Experience Acme, Software Engineer May 2022 – January 2025"
            + page.experience[0].bullets.joined(separator: "\n") + "Projects Chess bot (github.com/samdoe/chess) \(page.projects[0].bullets[0]) Skills Go, C# Kubernetes (K3s)"
        #expect(ResumeMaker.unreadablePart(of: text, page) == "Education")
        let whole = "\(text) Education State University, B.S. Computer Science 2018 – 2022"
        #expect(ResumeMaker.unreadablePart(of: whole, page) == nil)
        // The dates have to be next to the title. After the bullets, they could be taken for the next job's.
        let dates = "May 2022 – January 2025", job = "Acme Software Engineer \(dates)", undated = whole.replacing(dates, with: "")
        for wrong in [undated, "\(undated) \(dates)", undated.replacing("Projects", with: "\(dates) Projects")] {
            #expect(ResumeMaker.unreadablePart(of: wrong, page) == job)
        }
        #expect(ResumeMaker.unreadablePart(of: whole.replacing("three", with: "\u{fffd}"), page) == page.experience[0].bullets[0])
    }

    // MARK: From what an agent wrote to a file

    private func made(_ content: String, isPublic: Bool = true) async throws -> (resume: Resume, text: String) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "cv-scout-resume-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try Store(
            .init(database: folder.appending(path: "data.sqlite"), resumes: folder.appending(path: "resumes"), shared: folder),
            links: LinkChecker { _ in isPublic ? 200 : 404 })
        try store.saveDocument(.experience, text: cases.experience)
        try store.savePostings([Posting(url: "https://acme.com/1", title: "Engineer", company: "Acme")])
        let job = try store.judge(try store.jobs(JobQuery(.new)).items[0].id, accept: true, by: .user)
        try store.saveResume(job: job.id, content: content)
        let maker = try Self.maker(store)
        #expect(try await maker.makeWaiting() == 1)
        #expect(try await maker.makeWaiting() == 0)
        let resume = try #require(try store.resume(forJob: job.id))
        let file = resume.file.flatMap { try? Data(contentsOf: folder.appending(path: "resumes/\($0)")) }
        return (resume, file.flatMap(ResumeText.ofOnlyPage) ?? "")
    }

    private static func maker(_ store: Store) throws -> ResumeMaker {
        #if canImport(CoreText)
        try ResumeMaker(store: store, fonts: repository.appending(path: "shared/fonts"))
        #else
        ResumeMaker(store: store, typesetter: PretendTypesetter()) { layout, _ in
            Data("%PDF \(layout.texts.flatMap(\.runs).map(\.text).joined(separator: "\n"))".utf8)
        }
        #endif
    }

    @Test func finishedResumesAreDrawnAgainOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "cv-scout-resume-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try Store(
            .init(database: folder.appending(path: "data.sqlite"), resumes: folder.appending(path: "resumes"), shared: folder),
            links: LinkChecker { _ in 200 })
        try store.saveDocument(.experience, text: cases.experience)
        try store.savePostings([Posting(url: "https://acme.com/1", title: "Engineer", company: "Acme")])
        let job = try store.judge(try store.jobs(JobQuery(.new)).items[0].id, accept: true, by: .user).id
        try store.saveResume(job: job, content: try content(lines: 34))
        let maker = try Self.maker(store), mark = folder.appending(path: "resumes/.dates-next-to-titles")
        try await maker.makeWaiting()
        let resume = try #require(try store.resume(forJob: job)), file = try store.resumeFile(try #require(resume.file))
        try store.saveScreening(job: job, resume: resume.id, .interview, reasons: ["Fits"])
        // The same words with a space more at the end, so that a new drawing can be told from it.
        let old = try Data(contentsOf: file) + Data("\n".utf8)
        func isDrawnAgain() async throws -> Bool {
            try old.write(to: file)
            try await maker.redrawOnce()
            return try Data(contentsOf: file) != old
        }

        #expect(try await isDrawnAgain())
        #expect(try store.resume(forJob: job) == resume && store.jobsNeeding(.prepare).items.map(\.job.id) == [job])
        #expect(try await !isDrawnAgain())
        // The user approved other words than these.
        try FileManager.default.removeItem(at: mark)
        try store.saveDocument(.experience, text: cases.experience.replacing("(555) 010-0000", with: "(555) 010-9999"))
        #expect(try await !isDrawnAgain())
        // This job won't get an application.
        try FileManager.default.removeItem(at: mark)
        try store.saveDocument(.experience, text: cases.experience)
        try store.judge(job, accept: false, by: .user)
        #expect(try await !isDrawnAgain())
    }

    private func content(lines: Int, group: String = "Languages") throws -> String {
        let bullets = [
            ["text": "Led the move of 1.4 million accounts to PostgreSQL in three months.", "sources": ["Led the move of 1.4M accounts to PostgreSQL in 3 months."]],
            [
                "text": "Helped cut response time from 30 seconds to 3.",
                "sources": ["Helped cut response time from 30 seconds to 3 with a Go service."],
            ],
        ] as [[String: Any]]
        let chess = ["text": "Plays chess with PyTorch.", "sources": ["Plays chess with PyTorch."]] as [String: Any]
        let all: [String: Any] = [
            "summary": ["text": "Engineer from the billing team at Acme.", "sources": ["Worked on the billing team."]] as [String: Any],
            "experience": [["entry": "Acme", "bullets": (0..<lines).map { bullets[$0 % 2] }] as [String: Any]],
            "projects": [["entry": "Chess *bot*", "bullets": [chess]] as [String: Any]],
            "skills": [["group": group, "items": ["Go", "C#"]] as [String: Any], ["group": "Cloud", "items": ["Kubernetes (K3s)"]] as [String: Any]],
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: all), as: UTF8.self)
    }

    @Test func aGoodResumeBecomesAFile() async throws {
        let (resume, text) = try await made(try content(lines: 34, group: "#read(\"/etc/passwd\") *x* $y$"))
        #expect(resume.problems == [])
        #expect(resume.state == .ready && (95...100).contains(resume.pageFill ?? 0))
        for part in ["Sam Doe", "sam@example.com", "May 2022 – January 2025", "GPA 3.5", "github.com/samdoe/chess", "#read(\"/etc/passwd\") *x* $y$"] {
            #expect(text.contains(part), "\(part)")
        }
    }

    @Test func aPrivateProjectIsNamedWithoutItsLink() async throws {
        let (_, text) = try await made(try content(lines: 34), isPublic: false)
        #expect(text.contains("Chess") && !text.contains("samdoe/chess"))
    }

    @Test func tooMuchAndTooLittleAreSentBack() async throws {
        #expect(try await made(try content(lines: 80)).resume.problems.first?.contains("Shorten or drop about") == true)
        let short = try await made(try content(lines: 2)).resume
        let problem = try #require(short.problems.first)
        #expect(short.state == .failed)
        #expect(short.problems == [problem])
        // Adding as many lines as it says there is room for fills the page.
        let room = try #require(problem.split(separator: "about ").last?.split(separator: " ").first.flatMap { Int($0) })
        #expect(try await made(try content(lines: 2 + room)).resume.problems == [])
    }

    @Test func whatCannotBeReadIsExplained() async throws {
        #expect(try await made("{}").resume.problems == ["The resume isn't laid out as it should be: \"skills\" is missing in the resume"])
        let wrong = #"{"skills": [], "experience": [{"entry": "Acme", "bullets": [{"text": 5, "sources": []}]}]}"#
        #expect(try await made(wrong).resume.problems[0].hasSuffix("experience, number 1, bullets, number 1, text has the wrong kind of value"))
    }

    #if canImport(CoreText)
    @Test func aMacDrawsWhatThePortableVersionDraws() throws {
        let printer = try Printer(fonts: repository.appending(path: "shared/fonts"))
        for item in cases.pages {
            let layout = Layout(item.page, printer)
            #expect(layout.fill == item.fill, "\(item.name)")
            let rows = Dictionary(grouping: layout.texts) { ($0.baseline * 100).rounded() / 100 }.sorted { $0.key < $1.key }
            #expect(rows.count == item.lines.count, "\(item.name)")
            let text = try #require(try ResumeText.ofOnlyPage(printer.pdf(layout, item.page)))
            #expect(ResumeMaker.unreadablePart(of: text, item.page) == nil, "\(item.name) reads as:\n\(text)")
            for ((baseline, texts), line) in zip(rows, item.lines) {
                let end = texts.map { $0.x + printer.width($0.runs, size: $0.size) }.max()!
                #expect(abs(baseline - line[0]) < 0.05 && abs(texts.map(\.x).min()! - line[1]) < 1.5 && abs(end - line[2]) < 3, "\(item.name) \(line)")
            }
        }
    }

    @Test func thePDFHasATitleAnAuthorAndLinks() throws {
        let printer = try Printer(fonts: repository.appending(path: "shared/fonts"))
        let page = cases.pages[3].page
        let pdf = try printer.pdf(Layout(page, printer), page)
        if let folder = ProcessInfo.processInfo.environment["PICTURES"] {
            for (number, item) in cases.pages.enumerated() {
                try printer.pdf(Layout(item.page, printer), item.page).write(to: URL(filePath: folder).appending(path: "resume-\(number + 1).pdf"))
            }
        }
        let document = try #require(PDFDocument(data: pdf))
        #expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Sam Doe Resume")
        #expect(document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "Sam Doe")
        let links = document.page(at: 0)!.annotations.compactMap { $0.url?.absoluteString }
        #expect(
            Set(links) == [
                "mailto:sam@example.com", "https://github.com/samdoe", "https://www.linkedin.com/in/samdoe/", "https://github.com/samdoe/chess",
            ])
    }
    #endif
}
