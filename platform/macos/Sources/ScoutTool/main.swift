import AgentServer
import CVScoutCore
import Foundation

// For trying things out. Give it a folder of its own, never the app's.
//
// swift run ScoutTool <data folder>
//   Fills a new data folder with made-up jobs and applications. Open the app with it by setting CV_SCOUT_DATA.
// swift run ScoutTool many <data folder>
//   The same with 15,000 jobs and 300 applications, to see how fast things are.
// swift run ScoutTool serve <data folder> <port> [file.cvscout]
//   Runs only the MCP server, after importing the file if there is one.

var arguments = Array(CommandLine.arguments.dropFirst())
let isLarge = arguments.first == "many"
if isLarge { arguments.removeFirst() }
let repository = URL(filePath: #filePath).appending(path: "../../../../..").standardizedFileURL

func open(_ path: String) throws -> Store {
    let folder = URL(filePath: path)
    return try Store(.init(database: folder.appending(path: "cv-scout.sqlite"), resumes: folder.appending(path: "resumes"), shared: repository))
}

if arguments.first == "serve", (3...4).contains(arguments.count), let port = Int(arguments[2]) {
    let store = try open(arguments[1])
    if arguments.count == 4 { try store.importEverything(from: URL(filePath: arguments[3])) }
    let server = try await AgentServer(store: store, catalog: repository.appending(path: "shared/mcp.json"), version: "test", settings: .init(port: port)) {
        print($0, $1)
    }
    print("Listening on http://127.0.0.1:\(server.port)/mcp")
    while true { try await Task.sleep(for: .seconds(3600)) }
}
guard arguments.count == 1 else {
    print("Usage: ScoutTool [many] <data folder>, or ScoutTool serve <data folder> <port> [file.cvscout]")
    exit(2)
}
if FileManager.default.fileExists(atPath: URL(filePath: arguments[0]).appending(path: "cv-scout.sqlite").path) {
    print("Stopped: there is already data in \(arguments[0])")
    exit(1)
}
let store = try open(arguments[0])

let companies = ["Acme", "Globex", "Initech", "Hooli", "Stark Fab", "Wonka Labs", "Umbra Robotics", "Vandelay", "Cyberdyne", "Tyrell"]
let titles = ["Software Engineer", "Platform Engineer", "AI Engineer", "Embedded Software Engineer", "Backend Engineer"]
let places = ["Remote, US", "Denver, CO", "Austin, TX", "Reno, NV"]
let hour: TimeInterval = 3600
// As long as a real one, because long text takes time to lay out.
let details = isLarge ? "\n\n" + Array(repeating: "You design, build and look after services that many teams depend on, and you talk with the people who use them to find out what to make next. You write clear code with tests, review the work of others, and help to decide which tools we use.", count: 16).joined(separator: "\n\n") : ""

for (n, company) in companies.enumerated() {
    let source = try store.addSource(url: "https://jobs.lever.co/\(company.lowercased().replacing(" ", with: "-"))", name: company)
    let postings = (0..<(isLarge ? 1500 : 12)).map { i in
        let id = n * (isLarge ? 1500 : 12) + i
        return Posting(
            url: "\(source.url)/\(id)", title: "\(titles[id % titles.count]) \(id)", location: places[id % places.count],
            payMin: id % 3 == 0 ? nil : 90_000 + id * 500, payMax: id % 3 == 0 ? nil : 140_000 + id * 500,
            description: "We build things at \(company).\n\nYou'll work on them with us.\(details)", postedAt: .now.addingTimeInterval(-Double(id % 120) * 7 * hour),
            preferred: id % 4 == 0, score: id % 4)
    }
    try store.savePostings(postings, source: source.id, complete: true, listed: postings.count)
}
let applied = isLarge ? 300 : 46
let jobs = try stride(from: 0, to: isLarge ? 600 : 200, by: 200).flatMap { offset in
    var query = JobQuery(.all)
    (query.limit, query.offset) = (200, offset)
    return try store.jobs(query).items
}
for (n, job) in jobs.prefix(applied).enumerated() {
    let days = Double((n * n * 7) % 300)
    // Some were applied to without a resume from CV Scout.
    if n % 3 != 2 {
        let resume = try store.saveResume(job: job.id, content: "{}")
        try store.finishResume(resume.id, .pdf(Data("%PDF-1.7 made up".utf8), pageFill: 94))
    }
    let application = try store.addApplication(job: job.id, appliedAt: .now.addingTimeInterval(-days * 24 * hour))
    if n % 4 == 0 { try store.changeApplication(application.id, stage: Stage.allCases[1 + (n / 4) % 7]) }
    if n % 8 == 0 { try store.changeApplication(application.id, outcome: n == 24 ? .offer : .noOffer) }
    if n % 4 == 1 { try store.changeApplication(application.id, outcome: .noInterview) }
}
for (n, job) in jobs.dropFirst(applied).prefix(20).enumerated() {
    if n < 6 { try store.judge(job.id, accept: false, by: .agent, reason: "Asks for ten years of experience") }
    else { try store.rate(job.id, fit: 1 + n % 5, by: .agent, reason: "Misses one requirement") }
}
for job in jobs.suffix(12) { try store.judge(job.id, accept: true, by: .agent, reason: "Fits", rank: 2) }
// Prepared applications in each state, so every page has something to show.
try store.saveDocument(
    .experience,
    text: """
        # Sam Doe: master experience document

        ## Contact

        | Field | Value |
        |---|---|
        | Name | Sam Doe |
        | Email | sam@example.com |
        | Phone | (555) 010-0000 |
        | Location | Reno, NV |

        ## Professional experience

        ### Acme: Software Engineer (2020 – 2024)

        - Built a **parts catalog** that 20 people use each day, see [the project](https://example.com).
        - Cut the time of the nightly import from 3 hours to 10 minutes.

        ## Education and university work

        ## Projects

        ## Skills
        """)
try store.saveDocument(.relevantJobs, text: "# Relevant jobs\n\n- Software and AI engineering, anywhere in the U.S.")
try store.saveDocument(.applicationAnswers, text: "# Standard answers\n\n- Are you allowed to work in the U.S.? Yes.")
let answers = [
    FormAnswer(question: "Are you allowed to work in the U.S.?", answer: "Yes", source: .applicationAnswers),
    FormAnswer(question: "Why do you want to work here?", answer: "I like building tools that people use every day.", source: .written),
]
let shown = [
    Requirement("Builds tools that people use every day", shown: .yes, line: "Built a parts catalog that 20 people use each day"),
    Requirement("Data pipelines", required: false, shown: .weakly, line: "Cut the time of the nightly import from 3 hours to 10 minutes"),
]
// Two resumes that didn't pass: an agent improves the first one, and the user decides about the second.
for (n, job) in jobs.suffix(12).prefix(2).enumerated() {
    try store.judge(job.id, accept: true, by: .agent, reason: "Fits very well", rank: 1)
    try store.saveResume(job: job.id, content: "{}")
    guard let resume = try store.resume(forJob: job.id) else { continue }
    try store.finishResume(resume.id, .pdf(Data("%PDF-1.7 made up".utf8), pageFill: 96))
    try store.saveScreening(
        job: job.id, resume: resume.id, n == 0 ? .improve : .unqualified,
        reasons: ["The posting requires \(n == 0 ? "Kubernetes" : "a security clearance"), and the resume doesn't mention it."],
        changes: n == 0 ? ["Show work with Kubernetes in a job"] : [],
        requirements: shown + [Requirement(n == 0 ? "Kubernetes" : "An active security clearance", shown: .no)])
}
for (n, job) in jobs.suffix(8).enumerated() {
    try store.rate(job.id, fit: 1 + n % 5, by: .agent, reason: "Asks for three years of experience")
    try store.saveResume(job: job.id, content: "{}")
    guard n < 6, let resume = try store.resume(forJob: job.id) else { continue }
    try store.finishResume(resume.id, .pdf(Data("%PDF-1.7 made up".utf8), pageFill: 92))
    guard n < 5 else { continue }
    try store.saveScreening(job: job.id, resume: resume.id, .interview, reasons: ["It shows everything the posting asks for."], requirements: shown)
    let missing = n == 0 ? [MissingAnswer(question: "When can you start?", options: ["Now", "In two weeks"], why: "Only you know this")] : []
    let draft = try await store.saveDraft(
        job: job.id, formURL: "\(job.url)/apply", answers: answers, missing: missing, blocker: n == 1 ? "The form has a captcha." : nil, blockerKind: n == 1 ? .antiAI : nil)
    if n == 4 { try store.approve([.init(draft)]) }
}
// A list of approved applications that fills the window.
for job in isLarge ? Array(jobs.dropFirst(400).prefix(60)) : [] {
    try store.judge(job.id, accept: true, by: .agent, reason: "Machine learning features in products, Python, remote", rank: 1)
    try store.rate(job.id, fit: 5, by: .agent, reason: "Meets the minimums and most of what is preferred, and is light on statistics")
    try store.saveResume(job: job.id, content: "{}")
    guard let resume = try store.resume(forJob: job.id) else { continue }
    try store.finishResume(resume.id, .pdf(Data("%PDF-1.7 made up".utf8), pageFill: 95))
    try store.saveScreening(
        job: job.id, resume: resume.id, .interview,
        reasons: ["The pipeline of agents and the search that it does match what the posting asks for.", "Python, SQL and experience in production are all shown."],
        requirements: shown)
    try store.approve([.init(try await store.saveDraft(job: job.id, formURL: "\(job.url)/apply", answers: answers))])
}
// Accounts on job sites: one that works, one that needs the user, and an application left to the user before agents could have one.
try store.letAgentsUseAccounts(true)
for (n, job) in jobs.dropLast(12).suffix(3).enumerated() {
    try store.judge(job.id, accept: true, by: .user)
    try store.saveResume(job: job.id, content: "{}")
    guard let resume = try store.resume(forJob: job.id) else { continue }
    try store.finishResume(resume.id, .pdf(Data("%PDF-1.7 made up".utf8), pageFill: 95))
    try store.saveScreening(job: job.id, resume: resume.id, .interview, reasons: ["It shows everything the posting asks for."], requirements: shown)
    let draft = try await store.saveDraft(
        job: job.id, formURL: "https://careers\(n).example.com/jobs/\(job.id)/apply", answers: answers,
        blocker: n == 2 ? "The site wants an account before the form opens." : nil, blockerKind: n == 2 ? .accountNeeded : nil)
    guard n < 2 else { continue }
    try store.approve([.init(draft)])
    try store.startSubmission(job: job.id)
    _ = try store.accountToUse(job: job.id)
    try store.saveAccount(job: job.id, n == 0 ? .working : .locked, note: n == 0 ? nil : "The site says that the account is locked after too many tries.")
    try store.finishSubmission(job: job.id, n == 0 ? .sent : .notSent, note: n == 0 ? "Thank you for applying." : "The account is locked.", blocked: n == 1, blockerKind: n == 1 ? .accountNeeded : nil)
}
print("Filled \(arguments[0])")
