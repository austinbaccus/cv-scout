import Foundation
import Testing

@testable import CVScoutCore

@Suite struct BrowserTests {
    private let app: Installation
    private var store: Store { app.store }
    private var browser = JobBrowser()

    init() throws {
        app = try Installation()
        try app.store.savePostings((1...7).map {
            Posting(url: "https://a.com/\($0)", title: "Job \($0)", company: "Company \($0)", postedAt: .now.addingTimeInterval(-Double($0) * 86400))
        })
        browser.open(.found)
        browser.fit(rows: 3)
        try load()
    }

    private mutating func load() throws {
        browser.show(try store.jobs(browser.query))
        browser.show(try store.jobs(browser.query))
    }

    private mutating func decide(_ job: Job) throws {
        browser.leave(job.id)
        try store.judge(job.id, accept: false, by: .user)
        try load()
    }

    private var shown: [String] { browser.jobs?.map(\.title) ?? [] }

    @Test mutating func steppingGoesOnToTheNextPageAndBack() throws {
        #expect(shown == ["Job 1", "Job 2", "Job 3"] && browser.current?.title == "Job 1" && browser.pageCount == 3)
        browser.step(-1)
        #expect(browser.current?.title == "Job 1")
        for _ in 1...2 { browser.step(1) }
        #expect(browser.current?.title == "Job 3" && browser.pageNumber == 0)
        browser.step(1)
        // Until the page is here, more steps do nothing.
        browser.step(1)
        try load()
        #expect(shown == ["Job 4", "Job 5", "Job 6"] && browser.current?.title == "Job 4")
        browser.step(-1)
        try load()
        #expect(browser.current?.title == "Job 3" && browser.pageNumber == 0)
        browser.turnPage(-1)
        #expect(browser.pageNumber == 0)
        for _ in 1...3 { browser.turnPage(1) }
        try load()
        #expect(shown == ["Job 7"] && browser.pageNumber == 2)
        browser.step(1)
        #expect(browser.current?.title == "Job 7")
    }

    @Test mutating func theFilterForWhatTheUserHasToDoStaysInItsCircle() throws {
        browser.open(.needsAttention)
        browser.attention = .questions
        #expect(browser.query.attention == .questions)
        browser.open(.found)
        #expect(browser.query.attention == nil)
    }

    @Test mutating func theNextJobOpensAfterADecision() throws {
        browser.step(1)
        try decide(try #require(browser.current))
        #expect(browser.current?.title == "Job 3" && shown == ["Job 1", "Job 3", "Job 4"])
        // Deciding on another row leaves the open one open.
        try decide(try #require(browser.jobs?.first))
        #expect(browser.current?.title == "Job 3" && shown == ["Job 3", "Job 4", "Job 5"])
        // The last row makes way for the one that slides in.
        for _ in 1...2 { browser.step(1) }
        try decide(try #require(browser.current))
        #expect(browser.current?.title == "Job 6")
        // The last page empties out.
        browser.turnPage(1)
        try load()
        #expect(shown == ["Job 7"])
        try decide(try #require(browser.current))
        #expect(browser.pageNumber == 0 && shown == ["Job 3", "Job 4", "Job 6"])
        for _ in 1...3 { try decide(try #require(browser.current)) }
        #expect(browser.current == nil && shown == [])
    }

    @Test mutating func sortingSearchingAndOtherListsStartFromTheTop() throws {
        browser.turnPage(1)
        browser.sort(by: .posted)
        #expect(browser.pageNumber == 0 && browser.sort == .posted && browser.isDescending)
        browser.sort(by: .posted)
        #expect(!browser.isDescending)
        browser.sort(by: .posted)
        #expect(browser.sort == .best)
        browser.sort(by: .title)
        #expect(!browser.isDescending)
        browser.search = "company 7"
        try load()
        #expect(shown == ["Job 7"])
        browser.search = ""
        browser.narrow(to: .held)
        try load()
        #expect(shown == [])
        browser.open(.found)
        try load()
        #expect(browser.list == .all && browser.total == 7)
        browser.sort(by: .progress)
        browser.open(.resumeMade)
        try load()
        #expect(browser.sort == .progress && shown == [])
        browser.open(.notInterested)
        #expect(browser.sort == .best)
    }

    @Test mutating func aWindowOfAnotherSizeStaysAtTheSameJobs() throws {
        browser.turnPage(1)
        browser.fit(rows: 2)
        try load()
        #expect(shown.contains("Job 4"))
    }

    @Test func placesAndPay() throws {
        func job(_ location: String?, _ workplace: Workplace?, _ low: Int? = nil, _ high: Int? = nil) throws -> Job {
            let app = try Installation(), store = app.store
            try store.savePostings([Posting(url: "https://a.com/1", title: "T", company: "C", location: location, workplace: workplace, payMin: low, payMax: high)])
            return try store.jobs(JobQuery(.all)).items[0]
        }
        #expect(try job("Reno, NV", .hybrid).place == "Reno, NV · Hybrid" && job("Remote, US", .remote).place == "Remote, US")
        #expect(try job(nil, nil).place == "Location not stated" && job(nil, .onsite).place == "On-site")
        #expect(try job("Remote, US", nil).workMode == "Remote" && job("Reno", nil).workMode == nil)
        #expect(try job(nil, nil, 119_600, 150_000).pay == "$120k–$150k" && job(nil, nil, nil, 90_000).pay == "$90k" && job(nil, nil).pay == nil)
        #expect(try job("Reno, NV", nil).matches("reno  c") && !job("Reno, NV", nil).matches("reno x"))
    }
}
