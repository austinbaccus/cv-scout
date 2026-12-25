import Foundation
import Synchronization
import Testing

@testable import CVScoutCore
@testable import JobFinder

/// The Workday and SmartRecruiters readers against pretend sites.
struct SearchedTests {
    private static let home = "https://acme.wd1.myworkdayjobs.com/Jobs"
    private static let us = "United States of America"

    private struct Listed: Sendable { let path: String, title: String, place: String, country: String }

    private static let jobs = [
        Listed(path: "/job/Reno/Software-Engineer_1", title: "Software Engineer", place: "Reno", country: us),
        Listed(path: "/job/Pune/Software-Engineer_2", title: "Software Engineer", place: "2 Locations", country: "India"),
        Listed(path: "/job/Reno/Welder_3", title: "Welder", place: "Reno", country: us),
    ]

    private final class Site: Sendable {
        let filters = Mutex<[String]>([])
        let refusals = Mutex(0)
        let web: PretendWeb

        init(_ jobs: [Listed], countryFilter: Bool = false) {
            nonisolated(unsafe) weak var own: Site?
            web = PretendWeb { request in
                if own!.refusals.withLock({ left in left > 0 ? { left -= 1; return true }() : false }) { return .init(status: 429) }
                let path = String(request.url!.path.dropFirst("/wday/cxs/acme/Jobs".count))
                guard path == "/jobs" else {
                    guard let job = jobs.first(where: { $0.path == path }) else { return json(["errorCode": "S21"], status: 404) }
                    let info: [String: Any] = [
                        "title": job.title, "location": job.place, "startDate": "2026-12-01", "country": ["descriptor": job.country],
                        "jobDescription": "<p>Build software for $150,000 - $180,000</p>",
                    ]
                    return json(["jobPostingInfo": info, "hiringOrganization": ["name": "0100 Acme Inc."]])
                }
                let asked = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                #expect(asked["limit"] as? Int == 20)
                let used = asked["appliedFacets"] as! [String: [String]]
                own!.filters.withLock { $0.append(used.keys.joined()) }
                let listed = jobs.map { ["title": $0.title, "externalPath": $0.path, "locationsText": $0.place, "postedOn": "Posted 3 Days Ago"] }
                let countries: [String: Any] = ["facetParameter": "locationCountry", "values": [["id": Workday.usID]]]
                let facets: [Any] = countryFilter ? [["facetParameter": "locationMainGroup", "values": [countries]] as [String: Any]] : []
                return json(["total": jobs.count, "jobPostings": Array(listed.dropFirst(asked["offset"] as! Int).prefix(20)), "facets": facets] as [String: Any])
            }
            own = self
        }

        /// The postings that were opened.
        var opened: [String] { web.requests.filter { $0.contains("/job/") }.map { String($0.split(separator: "/").last!) } }
        var pages: Int { web.requests.count - opened.count }

        func read(saved: [(url: String, matters: Bool)] = [], since: Date? = nil) async throws -> Searched.Result {
            let clock = PretendClock().clock
            let site = try await Searched.site(.init(feed: "workday", board: "acme.wd1/Jobs"), web.web, Paces(clock: clock), now: .now)
            return try await Searched.read(site, saved: saved, filter: filter, since: since)
        }

        func peek() async throws -> (matches: Int, company: String?) {
            let site = try await Searched.site(.init(feed: "workday", board: "acme.wd1/Jobs"), web.web, Paces(clock: PretendClock().clock), now: .now)
            return try await Searched.peek(site, filter: filter, since: .now.addingTimeInterval(-86_400 * 60))
        }
    }

    @Test func opensOnlyTitlesThatFit() async throws {
        let site = Site(Self.jobs)
        let found = try await site.read()
        #expect(found.stillOpen.isEmpty && found.listed == 3)
        #expect(site.opened == ["Software-Engineer_1", "Software-Engineer_2"])
        let engineer = found.postings[0]
        #expect(engineer.url == "\(Self.home)/job/Reno/Software-Engineer_1" && engineer.applyUrl == engineer.url + "/apply")
        #expect(engineer.company == "Acme Inc." && engineer.payMax == 180_000 && engineer.location == "Reno, United States of America")
        #expect(filter.fits(engineer) && !filter.fits(found.postings[1]) && found.postings[2].description == nil)
    }

    @Test func usesTheSitesCountryFilterWhenItHasOne() async throws {
        let site = Site(Self.jobs, countryFilter: true)
        _ = try await site.read()
        #expect(site.filters.withLock { $0 } == ["", "locationCountry", "locationCountry", "locationCountry"])
    }

    @Test func savedPostingsAreOnlyOpenedWhenTheSearchMissesThem() async throws {
        let site = Site(Self.jobs + [Listed(path: "/job/Reno/Old_9", title: "Old", place: "Reno", country: Self.us)])
        let saved = [
            ("https://acme.wd1.myworkdayjobs.com/en-US/jobs/job/Reno/Software-Engineer_1", true),
            ("\(Self.home)/job/Pune/Software-Engineer_2", false), ("\(Self.home)/job/Reno/Gone_7", true),
            ("\(Self.home)/job/Reno/Rejected-and-gone_8", false), ("https://acme.com/careers/5", true),
        ].map { (url: $0.0, matters: $0.1) }
        let found = try await site.read(saved: saved)
        #expect(found.postings.map(\.title) == ["Welder", "Old"])
        #expect(site.opened == ["Gone_7"])
        #expect(found.stillOpen == [saved[0].url, saved[1].url, saved[4].url])
    }

    @Test func oldPostingsStayUnopenedWhenThereIsALimit() async throws {
        let site = Site(Self.jobs)
        _ = try await site.read(since: .now.addingTimeInterval(-2 * 86_400))
        #expect(site.opened.isEmpty)
    }

    @Test func aBigCompanyIsReadAPartAtATime() async throws {
        let site = Site((0..<14).map { Listed(path: "/job/Reno/Software-Engineer_\($0)", title: "Software Engineer", place: "Reno", country: Self.us) })
        let first = try await site.read()
        let rest = try await site.read(saved: first.postings.map { ($0.url, true) })
        #expect(first.postings.count == 10 && rest.stillOpen.count == 10 && rest.postings.count == 4)
        #expect(site.opened.count == 14 && Set(site.opened).count == 14)
    }

    @Test func peekNeedsAJobThatStillFitsWhenOpened() async throws {
        let all = try await Site(Self.jobs).peek()
        #expect(all.matches == 2 && all.company == "Acme Inc.")
        #expect(try await Site([Self.jobs[1]]).peek().matches == 0)
    }

    @Test func aSiteThatIsGoneDiffersFromOneThatIsDown() async throws {
        func read(_ answer: Web.Answer) async throws {
            let site = try await Searched.site(
                .init(feed: "workday", board: "acme.wd1/Jobs"), PretendWeb { _ in answer }.web, Paces(clock: PretendClock().clock), now: .now)
            _ = try await Searched.read(site, saved: [], filter: filter)
        }
        await expectProblem("has no site at") { try await read(.init(status: 404)) }
        await expectProblem("error 500") { try await read(.init(status: 500)) }
        await expectProblem("unexpected") { try await read(.init(status: 200, body: Data("<html>".utf8))) }
        await expectProblem("unexpected") { try await read(json([String: String]())) }
        await expectProblem("too many") { try await read(.init(status: 429)) }
        await expectProblem("isn't a Workday site") {
            _ = try await Searched.site(.init(feed: "workday", board: "acme"), .live(), Paces(clock: .real), now: .now)
        }
    }

    @Test func tooManyRequestsIsTriedAgain() async throws {
        let site = Site(Self.jobs)
        site.refusals.withLock { $0 = 2 }
        #expect(try await site.read().listed == 3)
    }

    @Test(arguments: [("Posted Today", 0), ("Posted Yesterday", 1), ("Posted 5 Days Ago", 5), ("Posted 30+ Days Ago", 31)])
    func workdayDates(text: String, days: Int) {
        let now = Date.now
        #expect(Workday.posted(text, now: now) == now.addingTimeInterval(-86_400 * Double(days)))
    }

    @Test func smartRecruiters() async throws {
        nonisolated(unsafe) let job: [String: Any] = [
            "id": "74400016", "name": "Data Engineer ", "company": ["name": "Acme"], "releasedDate": "2026-12-20T10:00:00.000Z",
            "location": ["fullLocation": "Reno, NV, United States", "hybrid": true] as [String: Any],
        ]
        let web = PretendWeb { request in
            if request.url!.path == "/v1/companies/Acme/postings" {
                #expect(request.url!.query!.contains("country=us"))
                return json(["totalFound": 1, "content": [job]] as [String: Any])
            }
            #expect(request.url!.path == "/v1/companies/Acme/postings/74400016")
            let sections: [String: Any] = [
                "qualifications": ["title": "You", "text": "<p>SQL</p>"], "jobDescription": ["title": "Job", "text": "<p>Pipelines</p>"],
                "videos": ["urls": [String]()],
            ]
            return json(job.merging(["jobAd": ["sections": sections], "applyUrl": "https://jobs.smartrecruiters.com/Acme/74400016-data"]) { $1 })
        }.web
        let paces = Paces(clock: PretendClock().clock)
        let site = try await Searched.site(.init(feed: "smartrecruiters", board: "Acme"), web, paces, now: .now)
        let posting = try #require(try await Searched.read(site, saved: [], filter: filter).postings.first)
        #expect(posting.url == "https://jobs.smartrecruiters.com/Acme/74400016" && posting.title == "Data Engineer")
        #expect(posting.workplace == .hybrid && posting.description == "Job\nPipelines\n\nYou\nSQL" && posting.postedAt != nil)
        let saved = "https://jobs.smartrecruiters.com/Acme/74400016-data-engineer"
        let again = try await Searched.read(site, saved: [(saved, true)], filter: filter)
        #expect(again.postings.isEmpty && again.stillOpen == [saved])
    }

    // MARK: Pace

    @Test func thePaceSlowsWhenRefusedAndRecoversSlowly() async throws {
        let clock = PretendClock()
        let pace = Pace(2, clock: clock.clock)
        await pace.refused()
        await pace.refused()  // On its way when the first one was refused.
        #expect(await pace.seconds == 4)
        let before = clock.seconds
        try await pace.wait()
        #expect(clock.seconds == before + Pace.pause)
        for _ in 0..<100 { await pace.allowed() }
        #expect(await (3.01..<4).contains(pace.seconds))
        for _ in 0..<1000 { await pace.allowed() }
        #expect(await pace.seconds == 2)
    }

    @Test func companiesOnOneServerShareAPace() async {
        let paces = Paces(clock: .real)
        let (first, second, other) = await (paces.workday("wd1"), paces.workday("wd1"), paces.workday("wd5"))
        #expect(first === second && first !== other)
    }

    @Test func aRequestThatWaitsStaysBackWhenTheServerRefusesAnother() async throws {
        let clock = PretendClock()
        let pace = Pace(10, clock: clock.clock)
        try await pace.wait()
        clock.onSleep.withLock { $0 = { await pace.refused() } }
        try await pace.wait()
        #expect(await clock.seconds >= pace.closedUntil)
    }
}
