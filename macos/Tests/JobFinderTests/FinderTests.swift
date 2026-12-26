import Foundation
import Synchronization
import Testing

@testable import CVScoutCore
@testable import JobFinder

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The finder with real records and a pretend web.
struct FinderTests {
    private final class Setting: Sendable {
        let store: Store
        let folder: URL
        let web: PretendWeb
        let finder: Finder
        let log = Mutex<[String]>([])

        init(companies: String? = nil, isSetUp: Bool = true, _ answer: @escaping @Sendable (URLRequest) throws -> Web.Answer) throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "cv-scout-finder-\(UUID().uuidString)")
            store = try Store(.init(database: folder.appending(path: "data.sqlite"), resumes: folder.appending(path: "resumes"), shared: folder), clock: { [cleaner = Cleaner(folder)] in
                withExtendedLifetime(cleaner) { .now }
            })
            _ = try store.saveProfile(profile())
            if isSetUp { try store.saveDocument(.relevantJobs, text: "# What counts") }
            // It won't search the web by itself.
            try store.addCandidates([], searched: true)
            var table: URL?
            if let companies {
                table = folder.appending(path: "companies.csv")
                try companies.write(to: table!, atomically: true, encoding: .utf8)
            }
            web = PretendWeb(answer)
            nonisolated(unsafe) weak var own: Setting?
            finder = Finder(
                store: store, companies: table, web: web.web, report: { text in own?.log.withLock { $0.append(text) } }, clock: PretendClock().clock)
            own = self
        }

        var source: Source { get throws { try store.sources()[0] } }
        func titles(_ list: JobList = .all) throws -> [String] { try store.jobs(JobQuery(list)).items.map(\.title).sorted() }
    }

    /// Deletes the folder when the store that holds on to it is gone. The setting itself can go earlier, while the store is still in use.
    private final class Cleaner: Sendable {
        let folder: URL
        init(_ folder: URL) { self.folder = folder }
        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    private static func lever(_ n: Int, _ title: String, daysOld: Double = 1) -> [String: Any] {
        [
            "text": title, "hostedUrl": "https://jobs.lever.co/acme/\(n)", "categories": ["location": "Remote, US"], "descriptionPlain": "Text",
            "createdAt": (Date.now.timeIntervalSince1970 - daysOld * 86_400) * 1000,
        ]
    }

    @Test func aNewSourceIsDetectedReadAndSaved() async throws {
        let setting = try Setting { _ in json([Self.lever(1, "AI Engineer"), Self.lever(2, "Staff Engineer")]) }
        try setting.store.addSource(url: "https://jobs.lever.co/acme")
        #expect(try await setting.finder.readSources(.quick) == 1)
        let source = try setting.source
        #expect(source.reader == .finder && source.feed == "lever" && source.board == "acme")
        #expect(source.lastCheckedAt != nil && source.lastError == nil && source.listed == 2)
        #expect(try setting.titles(.new) == ["AI Engineer"] && setting.titles(.rejected) == ["Staff Engineer"])
        #expect(try setting.store.jobs(JobQuery(.new)).items[0].preferred)
        // Nothing is due any more, and the log names nobody.
        #expect(try await setting.finder.readSources(.quick) == 0)
        #expect(setting.log.withLock { $0 } == ["The finder read 1 site"])
    }

    @Test func nothingIsReadBeforeTheUserSaidWhatTheyWant() async throws {
        let setting = try Setting(isSetUp: false) { _ in json([]) }
        try setting.store.addSource(url: "https://jobs.lever.co/acme")
        #expect(try await setting.finder.readSources(.quick) == 0)
        #expect(try await setting.finder.lookForCompanies(.quick) == 0)
        #expect(setting.web.requests.isEmpty)
    }

    @Test func aSiteWithoutAFeedIsLeftToAnAgent() async throws {
        let setting = try Setting { _ in .init(status: 200, body: Data("<p>Join us</p>".utf8)) }
        try setting.store.addSource(url: "https://acme.com/careers")
        try await setting.finder.readSources(.quick)
        #expect(try setting.source.reader == .agent && setting.source.lastCheckedAt == nil)
    }

    @Test func thePageTellsWhenTheAddressDoesNot() async throws {
        let page = #"<a href="https:\/\/jobs.ashbyhq.com\/acme\/1">Engineer</a>"#
        #expect(try await Feeds.detect("https://acme.com/careers", PretendWeb { _ in .init(status: 200, body: Data(page.utf8)) }.web)?.board == "acme")
        #expect(try await Feeds.detect("https://acme.com/careers", PretendWeb { _ in .init(status: 403, body: Data(page.utf8)) }.web) == nil)
        let sentOn = PretendWeb { _ in .init(status: 200, url: URL(string: "https://jobs.lever.co/acme")) }.web
        #expect(try await Feeds.detect("https://acme.com/careers", sentOn) == Feeds.Board(feed: "lever", board: "acme"))
    }

    @Test func aBrokenFeedIsReportedAndClosesNothing() async throws {
        let isBroken = Mutex(false)
        let setting = try Setting { _ in isBroken.withLock { $0 } ? .init(status: 500) : json([Self.lever(1, "AI Engineer")]) }
        try setting.store.addSource(url: "https://jobs.lever.co/acme")
        try await setting.finder.readSources(.quick)
        isBroken.withLock { $0 = true }
        try setting.store.requestCheck()
        try await setting.finder.readSources(.quick)
        #expect(try setting.source.lastError == "The lever feed answered with error 500")
        #expect(try setting.titles(.new) == ["AI Engineer"])
    }

    @Test func withoutInternetASourceStaysDue() async throws {
        let setting = try Setting { _ in throw URLError(.notConnectedToInternet) }
        try setting.store.addSource(url: "https://acme.com/careers")
        await #expect(throws: SiteProblem.offline) { try await setting.finder.readSources(.quick) }
        #expect(try setting.source.reader == .detect && setting.source.lastError == nil)
        #expect(try setting.store.dueSources(for: .finder).items.count == 1)
    }

    @Test func nothingIsSavedWhenOtherDataWasImportedMeanwhile() async throws {
        let setting = Mutex<Setting?>(nil)
        let made = try Setting { _ in
            let store = setting.withLock { $0!.store }
            let file = setting.withLock { $0!.folder.appending(path: "all.cvscout") }
            try store.exportEverything(to: file)
            try store.importEverything(from: file)
            return json([Self.lever(1, "AI Engineer")])
        }
        setting.withLock { $0 = made }
        try made.store.addSource(url: "https://jobs.lever.co/acme")
        try await made.finder.readSources(.quick)
        #expect(try made.titles().isEmpty && made.source.lastCheckedAt == nil)
        setting.withLock { $0 = nil }
    }

    @Test func aWorkdaySourceWaitsForTheSlowLoop() async throws {
        let setting = try Setting { _ in .init(status: 404) }
        try setting.store.addSource(url: "https://acme.wd1.myworkdayjobs.com/en-US/Jobs")
        #expect(try await setting.finder.readSources(.slow) == 0)
        #expect(try await setting.finder.readSources(.quick) == 1)
        #expect(try setting.source.board == "acme.wd1/Jobs" && setting.web.requests.isEmpty)
        #expect(try await setting.finder.readSources(.quick) == 0)
        #expect(try await setting.finder.readSources(.slow) == 1)
        #expect(try setting.source.lastError?.contains("has no site") == true)
    }

    @Test func companiesNobodyAddedAreCheckedAndTheMatchingOnesAdded() async throws {
        let table = "feed,board,name,industry\nlever,good,\"Good, Inc.\",\nlever,old,Old,\nlever,gone,Gone,\nlever,down,Down,\n"
        let setting = try Setting(companies: table) { request in
            switch request.url!.lastPathComponent {
            case "good": json([Self.lever(1, "AI Engineer"), Self.lever(2, "Chef")])
            case "old": json([Self.lever(3, "AI Engineer", daysOld: 60)])
            case "gone": .init(status: 404)
            default: .init(status: 500)
            }
        }
        #expect(try await setting.finder.lookForCompanies(.quick) == 4)
        #expect(try setting.store.sources().map(\.name) == ["Good, Inc."])
        #expect(try setting.source.imported && setting.source.url == "https://jobs.lever.co/good")
        // They wait a month for their next turn.
        #expect(try await setting.finder.lookForCompanies(.quick) == 0)
        // What it reads from there is only kept when it matches.
        #expect(try await setting.finder.readSources(.quick) == 1)
        #expect(try setting.titles() == ["AI Engineer"] && setting.source.listed == 2)
        #expect(setting.log.withLock { $0.joined() }.contains("Good") == false)
    }

    @Test func aBoardThatRefusesIsTriedThreeTimes() async throws {
        let setting = try Setting(companies: "feed,board,name,industry\nsmartrecruiters,Acme,Acme,\n") { _ in .init(status: 429) }
        try await setting.finder.lookForCompanies(.quick)
        for expected in [1, 1, 1, 0] { #expect(try await setting.finder.lookForCompanies(.slow) == expected) }
    }

    @Test func itStopsAtOnceWhenAsked() async throws {
        let setting = try Setting { _ in json([Self.lever(1, "AI Engineer")]) }
        try setting.store.addSource(url: "https://jobs.lever.co/acme")
        let work = Task { await setting.finder.run() }
        while try setting.titles().isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        work.cancel()
        await work.value
    }

    @Test(arguments: [
        ("https://acme.com/jobs?page=2", 404, "https://acme.com/jobs?page=2&ashby_jid=1", "https://jobs.ashbyhq.com/acme/1/application?embed=js"),
        ("https://acme.com/jobs", 200, "https://jobs.ashbyhq.com/acme/1", nil), ("https://jobs.ashbyhq.com/acme", 404, "https://jobs.ashbyhq.com/acme/1", nil),
    ])
    func jobsLinkToTheCompanysSiteWhenItsAshbyPagesAreOff(site: String, status: Int, url: String, apply: String?) async throws {
        let posting = Posting(url: "https://jobs.ashbyhq.com/acme/1", title: "Engineer")
        let web = PretendWeb { _ in .init(status: status) }.web
        let linked = try await Feeds.linkedToOwnSite([posting], .init(feed: "ashby", board: "acme"), site: site, web)
        #expect(linked[0].url == url && linked[0].applyUrl == apply)
    }

    @Test func greenhouse() async throws {
        let job: [String: Any] = [
            "id": 5, "absolute_url": "https://acme.com/jobs?gh_jid=5", "title": " AI Engineer ", "company_name": "Acme",
            "location": ["name": "Hybrid"], "offices": [["name": "Austin, TX"], ["name": "New York, NY"]],
            "content": "&lt;p&gt;Build &amp;amp; ship.&lt;/p&gt;&lt;ul&gt;&lt;li&gt;Python&lt;/li&gt;&lt;/ul&gt;",
            "metadata": [["name": "Location Type", "value": ["Remote"]] as [String: Any]],
            "pay_input_ranges": [["min_cents": 15_000_000, "max_cents": 19_000_000, "currency_type": "USD"] as [String: Any]],
            "first_published": "2026-12-01T10:00:00-05:00",
        ]
        let answer = json(["jobs": [job]])
        let found = try await Feeds.read(.init(feed: "greenhouse", board: "acme"), PretendWeb { _ in answer }.web)
        #expect(
            found == [
                Posting(
                    url: "https://acme.com/jobs?gh_jid=5", title: "AI Engineer", company: "Acme", location: "Hybrid: Austin, TX; New York, NY",
                    workplace: .remote, payMin: 150_000, payMax: 190_000, description: "Build & ship.\n• Python",
                    applyUrl: "https://job-boards.greenhouse.io/acme/jobs/5", postedAt: Date(timeIntervalSince1970: 1_796_137_200))
            ])
    }

    @Test func ashbyAddsTheCountryAndSkipsUnlisted() async throws {
        let job: [String: Any] = [
            "title": "Engineer", "jobUrl": "https://jobs.ashbyhq.com/acme/1", "location": "HQ",
            "address": ["postalAddress": ["addressCountry": "Germany"]], "publishedAt": "2026-11-05T02:20:02.702+00:00",
        ]
        let answer = json(["jobs": [job, job.merging(["isListed": false]) { $1 }]])
        let found = try await Feeds.read(.init(feed: "ashby", board: "acme"), PretendWeb { _ in answer }.web)
        #expect(found.map(\.location) == ["HQ, Germany"] && found[0].postedAt != nil)
    }

    @Test func aMissingBoardGivesAReadableError() async {
        await expectProblem("Lever has no board called “nope”") {
            _ = try await Feeds.read(.init(feed: "lever", board: "nope"), PretendWeb { _ in .init(status: 404) }.web)
        }
    }
}
