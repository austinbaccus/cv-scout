import CVScoutCore
import Crypto
import Foundation
import MCP

/// What each tool does. There is none to approve an application, or to export or import data: only the person using the app can.
struct Tools: Sendable {
    let store: Store
    let catalog: Catalog
    /// For Claude Code on this computer.
    var emailGuard: EmailGuard?
    /// How the text of a PDF is read.
    var readPDF: @Sendable (Data) -> String? = ResumeText.ofOnlyPage

    /// How long an agent leaves a site alone after browsing it.
    private static let browseAgain: TimeInterval = 24 * 3600

    /// - Parameters:
    ///   - host: How the agent reached this server, for links that work from where it is.
    ///   - isHere: Whether the agent runs on this computer.
    func call(_ name: String, _ given: [String: Value]?, host: String, isHere: Bool = false) async throws -> CallTool.Result {
        guard let tool = catalog.tools.first(where: { $0.name == name }), let name = ToolName(rawValue: name) else {
            throw MCPError.invalidParams("There is no tool with that name")
        }
        let arguments = try Arguments(given, for: tool)
        if name == .getResumeFile { return try resumeFile(job: arguments.get("job_id")) }
        if name == .getInstructions { return try .answer(.string(instructions(arguments.get("command"), isHere: isHere))) }
        return try .answer(await answer(name, arguments, host: host))
    }

    private func answer(_ name: ToolName, _ given: Arguments, host: String) async throws -> Value {
        switch name {
        case .getInstructions: return .string(try instructions(given.get("command"), isHere: false))

        // Finding jobs
        case .listSources:
            let found = try store.searchSources(given.get("query"), limit: given.get("limit"))
            return ["total": .int(found.total), "items": record(found.items)]
        case .startFinder:
            try store.requestCheck(of: .finder)
            return record(try store.finderProgress())
        case .finderProgress: return record(try store.finderProgress())
        case .listSourcesToBrowse: return record(try store.dueSources(for: .agent, every: Self.browseAgain).items)
        case .addSource:
            return record(try store.addSource(url: given.get("url"), name: given.find("name"), kind: given.find("kind"), industry: given.find("industry")))
        case .changeSource:
            let changes = Store.SourceChanges(enabled: try given.find("enabled"), industry: try given.find("industry"))
            return record(try store.changeSource(given.get("source_id"), changes))
        case .finishSource:
            try store.finishCheck(given.get("source_id"), error: given.find("problem"))
            return "Done"
        case .findKnownURLs: return record(try store.knownURLs(given.get("urls")))
        case .saveJobs:
            let postings = try given.get("jobs", as: [FoundJob].self).map { try $0.posting() }
            return record(try store.savePostings(postings, source: given.find("source_id")))

        // Reviewing jobs
        case .listJobs:
            var query = JobQuery(try given.get("status"))
            query.search = try given.get("query")
            query.limit = try given.get("limit")
            query.offset = try given.get("offset")
            let page = try store.jobs(query)
            return ["total": .int(page.total), "offset": .int(page.offset), "items": .array(page.items.map { record($0).without("description") })]
        case .getJob: return record(try store.job(given.get("job_id")))
        case .judgeJob:
            let accept = try given.get("accept", as: Bool.self), rank = try given.find("rank", as: Int.self)
            if accept, rank == nil { throw Problem.invalid("An accepted job needs a rank from 1 to 4") }
            let job = try store.judge(given.get("job_id"), accept: accept, by: .agent, reason: given.get("reason"), rank: rank)
            return record(job).only("id", "company", "title", "status", "rank", "reason")

        // The steps from a found job to a sent application
        case .listJobsNeeding:
            let step = try given.get("step", as: AgentStep.self)
            let found = try store.jobsNeeding(step, limit: given.get("limit"))
            // Whoever screens a resume knows no more than an employer would.
            let items = found.items.map { step == .screen ? ready($0).only("id", "company", "title") : ready($0) }
            return ["total": .int(found.total), "items": .array(items)]
        case .rateJob:
            let job = try store.rate(given.get("job_id"), fit: given.get("fit"), by: .agent, reason: given.get("reason"))
            return record(job).only("id", "company", "title", "fit", "fit_reason")
        case .saveResume: return status(try store.saveResume(job: given.get("job_id"), content: given.json("resume")), host)
        case .checkResume:
            guard let resume = try store.resume(forJob: given.get("job_id")) else { throw Problem.invalid("This job has no resume yet") }
            let content = try JSONDecoder().decode(Value.self, from: Data(resume.content.utf8))
            return status(resume, host).with(["content": content])
        case .getResumeFile: throw Problem.invalid("This tool answers with a file")
        case .getResumeToScreen: return try resumeToScreen(job: given.get("job_id"))
        case .saveScreening:
            let screening = try store.saveScreening(
                job: given.get("job_id"), resume: given.get("resume_id"), given.get("verdict"), reasons: given.get("reasons"),
                changes: given.get("changes"), requirements: given.get("requirements"))
            return record(screening).only("resume_id", "verdict")
        case .getSavedAnswers: return record(try store.savedAnswers())
        case .savePreparedApplication:
            return record(
                try await store.saveDraft(
                    job: given.get("job_id"), formURL: given.get("form_url"), answers: given.get("answers"), missing: given.get("missing"),
                    blocker: given.find("blocker")))
        case .getPreparedApplication: return prepared(try store.draft(forJob: given.get("job_id")), host)
        case .startSubmission: return prepared(try store.startSubmission(job: given.get("job_id")), host)
        case .finishSubmission:
            let draft = try store.finishSubmission(
                job: given.get("job_id"), given.get("result"), note: given.get("note"), missing: given.get("missing"), blocked: given.get("blocked"))
            return record(draft).only("job_id", "company", "title", "state", "progress")

        // Applications
        case .listApplications: return .array(try store.searchApplications(given.get("query"), in: given.get("state")).map(application))
        case .recordApplication:
            return application(try store.addApplication(job: given.get("job_id"), resume: given.find("resume"), notes: given.get("notes")))
        case .updateApplication:
            return application(
                try store.changeApplication(
                    given.get("application_id"), stage: given.find("stage"), outcome: given.find("outcome"), notes: given.find("notes"),
                    resume: given.find("resume")))
        case .getStats: return stats(try store.stats(in: TimeZone(identifier: given.get("time_zone")) ?? .gmt))

        // The user
        case .getProfile: return record(try store.profile())
        case .saveProfile:
            let changes = try given.get("changes", as: ProfileChanges.self)
            return record(try store.changeProfile(changes.apply))

        // Documents
        case .listDocuments: return record(try store.documentNames())
        case .readDocument: return .string(try store.document(named: given.get("name"), version: given.find("version")))
        case .editDocument:
            let document = try personal(given)
            let saved = try store.editDocument(document, replacing: given.get("old_text"), with: given.get("new_text"), note: given.get("note"))
            return record(saved).without("note").with(["name": record(document)])
        case .saveDocument:
            let document = try personal(given)
            let saved = try store.saveDocument(document, text: given.get("text"), note: given.get("note"))
            return record(saved).without("note").with(["name": record(document)])
        case .listDocumentVersions: return record(try store.versions(of: personal(given)))
        case .listResumes: return record(store.resumeFiles())
        case .readResume: return .string(try resumeText(given.get("name"), host))
        }
    }

    func instructions(_ command: String, isHere: Bool) throws -> String {
        let command = try store.instructions(named: command)
        return oldName + wording(command.text) + (command.name == "check-email" && isHere ? emailWarning : "")
    }

    /// Says so when nothing but the instructions keeps agents from sending email.
    private var emailWarning: String {
        guard let emailGuard, emailGuard.isPossible, (try? emailGuard.isOn()) != true else { return "" }
        return """


            ## The email guardrail is off

            If you are Claude Code: its settings on this computer don't block sending email. End your report with that, also when there was no news, and say that the switch
            "Never let agents send email" in CV Scout's settings blocks it. Don't change those settings yourself.
            """
    }

    private func personal(_ given: Arguments) throws -> PersonalDocument {
        guard let document = PersonalDocument(rawValue: try given.get("name")) else {
            throw Problem.invalid("Only these documents can be changed: \(PersonalDocument.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return document
    }

    private func ready(_ item: ReadyJob) -> Value {
        record(item.job).without("description").with([
            "resume_problems": record(item.resumeProblems), "resume_feedback": record(item.resumeFeedback as Any),
            "others_at_company": .int(item.othersAtCompany),
            "screening": item.screening.map { record($0).only("verdict", "reasons", "changes", "requirements") } ?? .null,
        ])
    }

    private func application(_ application: Application) -> Value {
        record(application).with(["events": .array(application.events.map { record($0).without("application_id") })])
    }

    private func stats(_ stats: Stats) -> Value {
        record(stats).with([
            "outcomes": .object(Dictionary(uniqueKeysWithValues: stats.outcomes.map { ($0.key.rawValue, .int($0.value)) })),
            "reached": .array(Stage.allCases.map { ["stage": .string($0.rawValue), "count": .int(stats.reached[$0] ?? 0)] }),
        ])
    }

    // MARK: - Resumes

    private func status(_ resume: Resume, _ host: String) -> Value {
        record(resume).only("job_id", "state", "problems", "page_fill", "feedback", "file").with(["download": link(resume.file, host)])
    }

    private func prepared(_ draft: Draft, _ host: String) -> Value { record(draft).with(["resume_download": link(draft.resume, host)]) }

    private func link(_ file: String?, _ host: String) -> Value {
        file.map { .string("http://\(host)\(ResumeLink.path)\($0)?download=true") } ?? .null
    }

    private func resumeFile(job: Int64) throws -> CallTool.Result {
        guard let resume = try store.resume(forJob: job), resume.state == .ready, let file = resume.file else {
            throw Problem.invalid("This job has no finished resume")
        }
        let path = try store.resumeFile(file)
        let pdf = try Data(contentsOf: path)
        let hash = SHA256.hash(data: pdf).map { String(format: "%02x", $0) }.joined()
        return .init(content: [
            .text("Name: \(path.lastPathComponent)\nBytes: \(pdf.count)\nSHA-256: \(hash)"),
            .resource(Resource.Content(uri: "resume://\(file)", body: .blob(pdf), mimeType: "application/pdf")),
        ])
    }

    private func resumeToScreen(job: Int64) throws -> Value {
        let (job, resume) = try store.resumeToScreen(job: job)
        guard let file = resume.file, let text = readPDF(try Data(contentsOf: store.resumeFile(file)))?.orNil else {
            throw Problem.invalid("The text of this resume can't be read. Skip it, and tell the user to ask for another one in CV Scout")
        }
        return record(job).only("company", "title", "location", "workplace", "url", "description")
            .with(["job_id": record(job.id), "resume_id": record(resume.id), "resume": .string(text)])
    }

    private func resumeText(_ name: String, _ host: String) throws -> String {
        let file = try store.resumeFile(name)
        guard ["md", "txt", "typ", "json", "html"].contains(file.pathExtension.lowercased()) else {
            return "Not a text file. Download it from \(link(name, host).stringValue ?? "")"
        }
        return try String(contentsOf: file, encoding: .utf8)
    }
}

/// Where the web server gives out resumes.
enum ResumeLink { static let path = "/api/resumes/" }

private struct FoundJob: Decodable {
    let url: String, title: String, company: String
    let location: String?, workplace: Workplace?, payMin: Int?, payMax: Int?
    let description: String?, applyUrl: String?, postedAt: Date?
    let preferred: Bool

    func posting() throws -> Posting {
        do {
            return Posting(
                url: try WebAddress.clean(url), title: title, company: company, location: location, workplace: workplace, payMin: payMin,
                payMax: payMax, description: description, applyUrl: try applyUrl?.orNil.map(WebAddress.clean), postedAt: postedAt,
                preferred: preferred)
        } catch let problem as Problem {
            throw Problem.invalid("\(title): \(problem.localizedDescription)")
        }
    }
}

private struct ProfileChanges: Decodable, Sendable {
    let jobTitles: [String]?, industries: [String]?, findCompanies: Bool?
    let payMin: Int?, payMax: Int?, desiredSalary: Int?
    let yearsMin: Int?, yearsMax: Int?
    let workplaces: [Workplace]?, preferRemote: Bool?, preferredPlaces: [String]?, anywhereInUs: Bool?
    let notes: String?

    @Sendable func apply(_ profile: inout Profile) {
        func set<T>(_ place: WritableKeyPath<Profile, T>, _ value: T?) { if let value { profile[keyPath: place] = value } }
        set(\.jobTitles, jobTitles)
        set(\.industries, industries)
        set(\.findCompanies, findCompanies)
        set(\.payMin, payMin)
        set(\.payMax, payMax)
        set(\.desiredSalary, desiredSalary)
        set(\.yearsMin, yearsMin)
        set(\.yearsMax, yearsMax)
        set(\.workplaces, workplaces)
        set(\.preferRemote, preferRemote)
        set(\.preferredPlaces, preferredPlaces)
        set(\.anywhereInUs, anywhereInUs)
        set(\.notes, notes)
    }
}
