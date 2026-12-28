import CVScoutCore
import Foundation
import Testing

@testable import AgentServer
@testable import MCP

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let repository = URL(filePath: #filePath).appending(path: "../../../../..").standardizedFileURL

/// A store with one accepted job, whose resume is ready.
private func store(isScreened: Bool = true) throws -> (Store, job: Int64) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "cv-scout-agents-\(UUID().uuidString)")
    let store = try Store(
        .init(database: folder.appending(path: "data.sqlite"), resumes: folder.appending(path: "resumes"), shared: repository),
        links: LinkChecker { _ in 200 })
    let experience = "# Sam Doe\n\n## Contact\n\n| Name | Sam Doe |\n| Email | sam@example.com |\n| Phone | (555) 010-0000 |\n| Location | Reno, NV |\n"
        + ["Professional experience", "Education and university work", "Projects", "Skills"].map { "\n## \($0)\n" }.joined()
    try store.saveDocument(.experience, text: experience)
    try store.saveDocument(.relevantJobs, text: "# What counts")
    try store.savePostings([Posting(url: "https://acme.com/1", title: "Engineer", company: "Acme", description: "Build things")])
    let job = try store.judge(try store.jobs(JobQuery(.new)).items[0].id, accept: true, by: .user, reason: "Fits", rank: 1).id
    let resume = try store.saveResume(job: job, content: #"{"skills":[]}"#)
    try store.finishResume(resume.id, .pdf(Data("%PDF-1.7 made up".utf8), pageFill: 97))
    if isScreened { try store.saveScreening(job: job, resume: resume.id, .interview, reasons: ["Fits"]) }
    return (store, job)
}

@Suite struct ToolTests {
    private let store: Store
    private let job: Int64
    private let tools: Tools

    init() throws {
        (store, job) = try AgentServerTests.store()
        tools = Tools(store: store, catalog: try Catalog(repository.appending(path: "shared/mcp.json")))
    }

    private func call(_ tool: ToolName, _ arguments: [String: Value] = [:]) async throws -> Value {
        try await tools.call(tool.rawValue, arguments, host: "mac.local:8080").structuredContent ?? .null
    }

    private func problem(_ tool: ToolName, _ arguments: [String: Value]) async -> String? {
        do { _ = try await call(tool, arguments); return nil } catch { return error.localizedDescription }
    }

    @Test func thereIsNoToolToApproveExportOrImport() {
        #expect(tools.catalog.tools.count == ToolName.allCases.count)
        #expect(!tools.catalog.tools.contains { $0.name.contains("approve") || $0.name.contains("port") })
        #expect(!tools.catalog.instructions.contains("website"))
    }

    @Test func onlyWhatTheUserApprovedIsHandedOutAndOnlyOnce() async throws {
        let id: [String: Value] = ["job_id": .int(Int(job))]
        let answers: Value = [["question": "Name", "answer": "Sam", "source": "experience"]]
        let saved = try await call(.savePreparedApplication, id.merging(["form_url": "https://acme.com/f", "answers": answers]) { $1 })
        #expect(saved.objectValue?["progress"] == "to_approve")
        #expect(await problem(.startSubmission, id) == "The user hasn't approved this application. Don't send it")

        try store.approve([.init(try store.draft(forJob: job))])
        let handed = try await call(.startSubmission, id).objectValue ?? [:]
        #expect(handed["state"] == "sending" && handed["answers"] == answers)
        #expect(handed["resume_download"]?.stringValue?.hasPrefix("http://mac.local:8080/api/resumes/") == true)
        #expect(await problem(.startSubmission, id) != nil)

        let sent = try await call(.finishSubmission, id.merging(["result": "sent", "note": "Thanks!"]) { $1 })
        #expect(sent.objectValue?["progress"] == "applied")
        let application = try await call(.listApplications).objectValue?["result"]?.arrayValue?.first?.objectValue
        #expect(application?["events"]?.arrayValue?.first?.objectValue?.keys.sorted() == ["at", "outcome", "stage"])
    }

    @Test func anAccountComesWithTheNameOfItsPasswordOnly() async throws {
        let id: [String: Value] = ["job_id": .int(Int(job))]
        let form: [String: Value] = ["form_url": "https://careers.acme.com/x", "answers": [["question": "Name", "answer": "Sam", "source": "experience"]]]
        _ = try await call(.savePreparedApplication, id.merging(form) { $1 })
        #expect(try await call(.listJobsNeeding, ["step": "submit"]).objectValue?["may_use_accounts"] == false)
        #expect(try await call(.listJobsNeeding, ["step": "rate"]).objectValue?["may_use_accounts"] == nil)
        try store.letAgentsUseAccounts(true)
        let list = try await call(.listJobsNeeding, ["step": "submit"]).objectValue
        #expect(list?["may_use_accounts"] == true && list?["no_accounts_on"]?.arrayValue?.contains("linkedin.com") == true)
        #expect(await problem(.getSiteAccount, id)?.contains("being sent") == true)
        try store.approve([.init(try store.draft(forJob: job))])
        _ = try await call(.startSubmission, id)

        let given = try await call(.getSiteAccount, id.merging(["sign_in_url": "https://login.acme.com/in"]) { $1 }).objectValue ?? [:]
        #expect(given.keys.sorted() == ["confirmation_links", "email", "note", "password", "site", "state", "username"] && given["state"] == "new")
        let password = try store.password(ofAccount: store.siteAccounts()[0].id)
        #expect(given["password"]?.stringValue?.hasPrefix("CV_SCOUT_PASSWORD_") == true && given["password"] != .string(password))
        let saved = try await call(.saveSiteAccount, id.merging(["state": "waiting", "username": "sam"]) { $1 })
        #expect(saved == ["site": "login.acme.com", "state": "waiting", "username": "sam", "note": .null])
        #expect(await problem(.saveSiteAccount, id.merging(["state": "new"]) { $1 }) != nil)
    }

    @Test func aResumeIsScreenedWithOnlyWhatAnEmployerHas() async throws {
        let (store, job) = try AgentServerTests.store(isScreened: false)
        var tools = Tools(store: store, catalog: self.tools.catalog)
        tools.readPDF = { String(decoding: $0, as: UTF8.self) }
        try store.rate(job, fit: 2, by: .agent, reason: "Hard to get")
        func call(_ tool: ToolName, _ arguments: [String: Value]) async throws -> [String: Value] {
            try await tools.call(tool.rawValue, arguments, host: "").structuredContent?.objectValue ?? [:]
        }
        #expect(try await call(.listJobsNeeding, ["step": "screen"])["items"] == [["id": .int(Int(job)), "company": "Acme", "title": "Engineer"]])
        let given = try await call(.getResumeToScreen, ["job_id": .int(Int(job))])
        #expect(given.keys.sorted() == ["company", "description", "job_id", "location", "resume", "resume_id", "title", "url", "workplace"])
        #expect(given["resume"] == "%PDF-1.7 made up" && given["description"] == "Build things")

        let verdict: [String: Value] = [
            "job_id": .int(Int(job)), "resume_id": given["resume_id"]!, "verdict": "improve", "reasons": ["No Go"], "changes": ["Show Go"],
            "requirements": [["requirement": "Go", "shown": "no"]],
        ]
        #expect(try await call(.saveScreening, verdict)["verdict"] == "improve")
        let waiting = try await call(.listJobsNeeding, ["step": "resume"])["items"]?.arrayValue?.first?.objectValue?["screening"]?.objectValue
        #expect(waiting?["reasons"] == ["No Go"] && waiting?["changes"] == ["Show Go"])
        #expect(waiting?["requirements"] == [["requirement": "Go", "required": true, "shown": "no", "line": .null]])
        await #expect(throws: Problem.self) { _ = try await call(.saveScreening, verdict) }
    }

    @Test func aResumeComesAsAFile() async throws {
        let content = try await tools.call("get_resume_file", ["job_id": .int(Int(job))], host: "").content
        guard case .text(let about, _, _) = content[0], case .resource(let file, _, _) = content[1] else { Issue.record("\(content)"); return }
        #expect(about.hasPrefix("Name: Sam-Doe-Resume-Acme.pdf\nBytes: 16\nSHA-256: "))
        #expect(file.body == .blob(Data("%PDF-1.7 made up".utf8)))
    }

    @Test func recordsAreWrittenAsThePortableVersionWritesThem() async throws {
        let found = try await call(.getJob, ["job_id": .int(Int(job))]).objectValue ?? [:]
        #expect(found["description"] == "Build things" && found["pay_min"] == .null && found["decided_by"] == "user")
        #expect(found["found_at"]?.stringValue?.wholeMatch(of: /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{6})?Z/) != nil)
        #expect(record(Date(timeIntervalSince1970: 1.05)) == "1970-01-01T00:00:01.050000Z")
        #expect(record(Date(timeIntervalSince1970: 1)) == "1970-01-01T00:00:01Z")
    }

    @Test func slightlyWrongTypesArePutRight() async throws {
        #expect(try await call(.getJob, ["job_id": .string("\(job)")]).objectValue?["title"] == "Engineer")
        let jobs = #"[{"url": "https://b.com/1", "title": "Nurse", "company": "B", "posted_at": "2026-12-20"}]"#
        #expect(try await call(.saveJobs, ["jobs": .string(jobs)]).objectValue?["added"] == 1)
        #expect(try await call(.listJobs, ["limit": 5.0]).objectValue?["total"] == 1)
    }

    @Test func mistakesAreExplained() async throws {
        #expect(await problem(.getJob, [:]) == "job_id is missing")
        #expect(await problem(.getJob, ["job_id": "x"]) == "job_id has to be a whole number")
        #expect(await problem(.listJobs, ["status": "old"]) == "status has to be one of: new, held, accepted, rejected, all")
        #expect(await problem(.saveJobs, ["jobs": [["url": "https://a.com", "title": "T"]]]) == "jobs[0].company is missing")
        #expect(await problem(.saveJobs, ["jobs": [["url": "javascript:x", "title": "T", "company": "C"]]]) == "T: Not a web address: javascript:x")
        #expect(await problem(.saveProfile, ["changes": ["years_min": 99]]) == "changes.years_min has to be at most 60")
        #expect(await problem(.listJobsNeeding, ["step": "rate", "limit": 0]) == "limit has to be at least 1")
        #expect(await problem(.judgeJob, ["job_id": .int(Int(job)), "accept": true, "reason": "x"]) == "An accepted job needs a rank from 1 to 4")
        #expect(await problem(.saveDocument, ["name": "job-fit", "text": "x", "note": "x"])?.hasPrefix("Only these documents can be changed") == true)
    }

    @Test func onlyWhatIsGivenChangesInTheProfile() async throws {
        let before = try store.profile()
        let after = try await call(.saveProfile, ["changes": ["job_titles": ["Dental Hygienist"], "pay_min": 1]])
        #expect(after.objectValue?["job_titles"] == ["Dental Hygienist"])
        var expected = before
        (expected.jobTitles, expected.payMin) = (["Dental Hygienist"], 1)
        #expect(try store.profile() == expected)
    }
}

@Suite struct ServerTests {
    @Test func namesOfThisMacAndTheHomeNetworkAreAllowed() {
        let check = RequestGuard(allowedHosts: ["scout.example.com"])
        for host in ["localhost:8080", "127.0.0.1:8080", "192.168.1.4", "[::1]:8080", "mac.local:8080", "Mac.LAN", "scout.example.com:80", "localhost."] {
            #expect(check.allows(host: host), "\(host)")
        }
        for host in ["", "evil.com", "evil.com:8080", "127.0.0.1.evil.com", "local.evil.com", "a@localhost", ":8080", "evil.com/.local", "a:b:c"] {
            #expect(!check.allows(host: host), "\(host)")
        }
    }

    @Test func otherWebsitesAreKeptOut() {
        func problem(_ method: String, _ origin: String?) -> String? { RequestGuard().problem(method: method, host: "localhost:8080", origin: origin) }
        #expect(problem("POST", nil) == nil && problem("POST", "http://localhost:8080") == nil && problem("GET", "https://evil.com") == nil)
        for origin in ["https://evil.com", "http://localhost:3000", "null", ""] { #expect(problem("POST", origin) != nil, "\(origin)") }
    }

    private func ask(
        _ server: AgentServer, _ path: String, _ body: String? = nil, _ headers: [String: String] = [:]
    ) async throws -> (status: Int, text: String, type: String?) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)\(path)")!)
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let answer = response as! HTTPURLResponse
        return (answer.statusCode, String(decoding: data, as: UTF8.self), answer.value(forHTTPHeaderField: "Content-Type"))
    }

    @Test func agentsWithAnyVersionOfTheProtocolCanConnect() async throws {
        let (store, job) = try AgentServerTests.store()
        let claude = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: claude) }
        let server = try await AgentServer(store: store, catalog: repository.appending(path: "shared/mcp.json"), version: "1", settings: .init(port: 0), claude: claude)
        for version in ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"] {
            let hello = """
                {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\(version)","capabilities":{},"clientInfo":{"name":"a","version":"1"}}}
                """
            let answer = try await ask(server, "/mcp", hello)
            #expect(answer.status == 200 && answer.type == "application/json" && answer.text.contains(#""protocolVersion":"\#(version)""#))
        }
        let call = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_job","arguments":{"job_id":\#(job)}}}"#
        #expect(try await ask(server, "/mcp", call).text.contains("Build things"))
        #expect(try await ask(server, "/mcp", call, ["Origin": "https://evil.com"]).status == 403)
        let prompt = #"{"jsonrpc":"2.0","id":3,"method":"prompts/get","params":{"name":"cv-set-up"}}"#
        #expect(try await ask(server, "/mcp", prompt).text.contains("start_finder"))

        let list = #"{"jsonrpc":"2.0","id":4,"method":"prompts/list"}"#
        #expect(try await ask(server, "/mcp", list).text.contains(#""name":"cv-find-jobs""#))
        // Claude Code gets slash commands instead, if it has its folder here.
        let claudeCode = ["User-Agent": "claude-code/2.1.358 (cli)"]
        #expect(try await ask(server, "/mcp", list, claudeCode).text.contains("cv-find-jobs"))
        #expect(!FileManager.default.fileExists(atPath: claude.path))
        let own = claude.appending(path: "skills/cv-rate-jobs/SKILL.md")
        try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "My own".write(to: own, atomically: true, encoding: .utf8)
        // Not every program asks for the prompts.
        _ = try await ask(server, "/mcp", #"{"jsonrpc":"2.0","id":5,"method":"tools/list"}"#)
        #expect(FileManager.default.fileExists(atPath: claude.appending(path: "skills/cv-find-jobs/SKILL.md").path))
        // Claude Desktop connects through mcp-remote, which calls itself this.
        #expect(try await ask(server, "/mcp", list, ["User-Agent": "node"]).text.contains("cv-find-jobs"))
        #expect(try await !ask(server, "/mcp", list, claudeCode).text.contains("cv-find-jobs"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: claude.appending(path: "skills").path).count == 8)
        #expect(try String(contentsOf: own, encoding: .utf8) == "My own")
        let skill = try await ask(server, "/api/commands/cv-submit-applications.md")
        #expect(skill.status == 200 && skill.text.hasPrefix("---\nname: cv-submit-applications\ndescription: \"CV Scout: "))
        #expect(skill.text.contains(#"get_instructions("submit-applications")"#) && !skill.text.contains("website"))
        #expect(try await ask(server, "/api/commands/cv-nothing.md").status == 404)

        let resume = try #require(try store.resume(forJob: job)?.file)
        let file = try await ask(server, "/api/resumes/\(resume)?download=true")
        #expect(file.status == 200 && file.text == "%PDF-1.7 made up" && file.type == "application/pdf")
        for path in ["/api/resumes/..%2Fdata.sqlite", "/api/drafts/approve", "/api/data-file", "/"] {
            #expect(try await ask(server, path).status == 404, "\(path)")
        }

        // Another copy can't have the same port, and gets it when this one stops.
        let taken = AgentServer.Settings(port: server.port)
        await #expect(throws: (any Error).self) {
            try await AgentServer(store: store, catalog: repository.appending(path: "shared/mcp.json"), version: "1", settings: taken)
        }
        await server.stop()
        let next = try await AgentServer(store: store, catalog: repository.appending(path: "shared/mcp.json"), version: "1", settings: taken)
        await next.stop()
    }
}
