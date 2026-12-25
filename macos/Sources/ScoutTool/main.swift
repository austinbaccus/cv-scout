import CVScoutCore
import Foundation

// Usage: swift run ScoutTool <data folder>
// Fills a new data folder with made-up jobs and applications. Open the app with it by setting CV_SCOUT_DATA.

guard CommandLine.arguments.count == 2 else {
    print("Usage: ScoutTool <data folder>")
    exit(2)
}
let folder = URL(filePath: CommandLine.arguments[1])
if FileManager.default.fileExists(atPath: folder.appending(path: "cv-scout.sqlite").path) {
    print("Stopped: there is already data in \(folder.path)")
    exit(1)
}
let store = try Store(
    .init(database: folder.appending(path: "cv-scout.sqlite"), resumes: folder.appending(path: "resumes"), shared: folder))

let companies = ["Acme", "Globex", "Initech", "Hooli", "Stark Fab", "Wonka Labs", "Umbra Robotics", "Vandelay", "Cyberdyne", "Tyrell"]
let titles = ["Software Engineer", "Platform Engineer", "AI Engineer", "Embedded Software Engineer", "Backend Engineer"]
let places = ["Remote, US", "Denver, CO", "Austin, TX", "Reno, NV"]
let hour: TimeInterval = 3600

for (n, company) in companies.enumerated() {
    let source = try store.addSource(url: "https://jobs.lever.co/\(company.lowercased().replacing(" ", with: "-"))", name: company)
    let postings = (0..<12).map { i in
        let id = n * 12 + i
        return Posting(
            url: "\(source.url)/\(id)", title: "\(titles[id % titles.count]) \(id)", location: places[id % places.count],
            payMin: id % 3 == 0 ? nil : 90_000 + id * 500, payMax: id % 3 == 0 ? nil : 140_000 + id * 500,
            description: "We build things at \(company).\n\nYou'll work on them with us.", postedAt: .now.addingTimeInterval(-Double(id) * 7 * hour),
            preferred: id % 4 == 0, score: id % 4)
    }
    try store.savePostings(postings, source: source.id, complete: true, listed: postings.count)
}
let jobs = try store.jobs({ var query = JobQuery(.all); query.limit = 200; return query }()).items
for (n, job) in jobs.prefix(46).enumerated() {
    let days = Double((n * n * 7) % 300)
    let application = try store.addApplication(job: job.id, appliedAt: .now.addingTimeInterval(-days * 24 * hour))
    if n % 4 == 0 { try store.changeApplication(application.id, stage: Stage.allCases[1 + (n / 4) % 7]) }
    if n % 8 == 0 { try store.changeApplication(application.id, outcome: n == 24 ? .offer : .noOffer) }
    if n % 4 == 1 { try store.changeApplication(application.id, outcome: .noInterview) }
}
for job in jobs.suffix(12) { try store.judge(job.id, accept: true, by: .agent, reason: "Fits", rank: 2) }
print("Filled \(folder.path)")
