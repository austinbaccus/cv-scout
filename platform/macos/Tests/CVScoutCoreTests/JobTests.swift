import Foundation
import Testing

@testable import CVScoutCore

struct JobTests {
    let app: Installation
    var store: Store { app.store }

    init() throws { app = try Installation() }

    @Test func collectingTwiceAddsNothingAndClosesWhatIsGone() throws {
        let source = try store.addSource(url: "https://jobs.lever.co/acme").id
        let first = [posting(1), posting(2), posting(3, title: "Staff Engineer", rejection: "Too senior")]
        var counts = try store.savePostings(first, source: source, complete: true)
        #expect(counts.added == 3 && counts.toReview == 2)
        counts = try store.savePostings(Array(first.dropFirst()), source: source, complete: true)
        #expect(counts.added == 0 && counts.updated == 2 && counts.closed == 1)
        #expect(try app.queue() == [2])
        try store.savePostings(first, source: source, complete: true)
        #expect(try app.queue() == [2, 1])
    }

    @Test func badAddressesAreCountedAndTheSourceNamesTheCompany() throws {
        let source = try store.addSource(url: "https://jobs.lever.co/acme").id
        var good = posting(1, company: nil, preferred: true)
        good.url = "https://jobs.lever.co/acme/1?utm_source=x"
        var bad = good
        bad.url = "javascript:alert(1)"
        let counts = try store.savePostings([good, bad], source: source, complete: true)
        #expect(counts.toReview == 1 && counts.invalid == 1)
        let job = try #require(try store.jobs(JobQuery(.new)).items.first)
        #expect(job.company == "Acme" && job.url == "https://jobs.lever.co/acme/1" && job.preferred && job.sourceName == "Acme")
    }

    @Test func theSameJobAtTwoAddressesIsSavedOnce() throws {
        try store.savePostings([posting(1)])
        #expect(try store.savePostings([posting(9, title: "Software Engineer 2", company: "Acme, Inc.")]).duplicates == 1)
    }

    @Test func aRefreshNeverOverridesADecision() async throws {
        let both = [posting(1), posting(2, title: "Chef", rejection: "Not a software title")]
        try store.savePostings(both)
        try store.judge(1, accept: false, by: .user, reason: "No")
        try store.judge(2, accept: true, by: .user)
        try store.savePostings(both)
        #expect(try store.job(1).reason == "No")
        let chef = try store.job(2)
        #expect(chef.status == .accepted && chef.description == "Do it")
        await expectRefused("already decided") { try store.judge(1, accept: true, by: .agent, reason: "Better", rank: 1) }
    }

    @Test func rankThenPreferredPlacesComeFirst() throws {
        try store.savePostings([posting(1), posting(2, preferred: true), posting(3)])
        for (id, rank) in [(1, 2), (2, 2), (3, 1)] as [(Int64, Int)] { try store.judge(id, accept: true, by: .agent, rank: rank) }
        #expect(try app.queue(.accepted) == [3, 2, 1])
    }

    @Test func sortingByAnyColumn() throws {
        try store.savePostings([
            posting(1, title: "backend engineer", company: "acme", location: "Miami, FL", workplace: .hybrid, payMin: 100_000, payMax: 300_000, postedAt: date("2026-12-01")),
            posting(2, title: "AI Engineer", company: "Zeta", location: nil),
            posting(3, title: "Web Engineer", company: "Beta", location: "Austin, TX or remote", payMin: 150_000, payMax: 200_000, postedAt: date("2026-12-05")),
        ])
        // Jobs that don't state something come last both ways.
        let expected: [(JobSort, [Int], [Int])] = [
            (.title, [2, 1, 3], [3, 1, 2]), (.location, [3, 1, 2], [1, 3, 2]), (.pay, [1, 3, 2], [1, 3, 2]), (.company, [1, 3, 2], [2, 3, 1]),
            (.workplace, [1, 3, 2], [3, 1, 2]), (.posted, [1, 3, 2], [3, 1, 2]),
        ]
        for (sort, up, down) in expected {
            var query = JobQuery(.new)
            query.sort = sort
            #expect(try app.queue(query) == up, "\(sort)")
            query.descending = true
            #expect(try app.queue(query) == down, "\(sort) down")
        }
    }

    @Test func filteringByRemote() throws {
        try store.savePostings([
            posting(1, company: "A", workplace: .remote), posting(2, company: "B", location: "Remote, US"),
            posting(3, company: "C", location: "Remote or Seattle, WA", workplace: .hybrid), posting(4, company: "D"),
            posting(5, company: "E", location: nil),
        ])
        var query = JobQuery(.new)
        query.remote = true
        #expect(try Set(app.queue(query)) == [1, 2])
        query.remote = false
        #expect(try Set(app.queue(query)) == [3, 4, 5])
    }

    @Test func searchTreatsWildcardsAsTextAndIgnoresCaseInEveryLanguage() throws {
        try store.savePostings([posting(1), posting(2, title: "Ärztin", company: "Klinik")])
        func total(_ words: String) throws -> Int {
            var query = JobQuery(.all)
            query.search = words
            return try store.jobs(query).total
        }
        #expect(try total("acme seattle") == 1 && total("%") == 0 && total("ärzt") == 1 && total("ÄRZT klin") == 1)
    }

    @Test func addingAJobByHand() async throws {
        #expect(try store.addJob(url: "https://x.com/1", title: "Chief Tinkerer", company: "X").status == .accepted)
        await expectRefused("already saved") { try store.addJob(url: "https://x.com/1/", title: "Chief Tinkerer", company: "X") }
        await expectRefused("another address") { try store.addJob(url: "https://x.com/2", title: "Chief tinkerer", company: "X Inc.") }
        await expectRefused("title") { try store.addJob(url: "https://x.com/3", title: " ", company: "X") }
        #expect(try store.knownURLs(["https://x.com/1?utm_source=a", "https://x.com/9", "nonsense"]) == ["https://x.com/1?utm_source=a"])
    }

    @Test func onlyTwelveJobsPerCompanyAreInPlay() throws {
        try store.savePostings((1...15).map { posting($0, company: $0 == 1 ? "ACME" : "Acme", score: $0) } + [posting(99, company: "Zeta", score: 0)])
        #expect(try app.queue() == Array((4...15).reversed()) + [99] && app.queue(.held) == [3, 2, 1])
        let jobs = try store.stats().jobs
        #expect(jobs.toApply == 0 && jobs.toReview == 13 && jobs.held == 3 && jobs.foundThisWeek == 16)
        // A rejected job makes room, and an accepted one keeps its place, also after applying.
        try store.judge(app.id(15), accept: false, by: .agent, reason: "No")
        #expect(try app.queue() == Array((3...14).reversed()) + [99])
        try store.judge(app.id(14), accept: true, by: .agent, reason: "Yes", rank: 1)
        #expect(try app.queue() == Array((3...13).reversed()) + [99])
        let application = try store.addApplication(job: app.id(14))
        #expect(try app.queue() == Array((3...13).reversed()) + [99])
        try store.changeApplication(application.id, appliedAt: date("2026-01-01"))
        #expect(try app.queue() == Array((2...13).reversed()) + [99])
    }

    @Test func theQueueWeighsScorePlaceAndAge() throws {
        let old = date("2026-01-01")
        try store.savePostings([
            posting(1, company: "A", postedAt: old, score: 3), posting(2, company: "B", postedAt: .now, score: 2),
            posting(3, company: "C", postedAt: old, preferred: true, score: 2), posting(4, company: "D", postedAt: .now, preferred: true, score: 2),
        ])
        #expect(try app.queue() == [4, 2, 3, 1])
    }

    @Test func postingsThatWereNotOpenedAgainStayOpen() throws {
        let source = try store.addSource(url: "https://jobs.lever.co/acme").id
        try store.savePostings([posting(1), posting(2)], source: source, complete: true)
        #expect(try store.savedPostings(of: source).allSatisfy { $0.open && $0.status == .new })
        #expect(try store.savePostings([], source: source, complete: true, stillOpen: [posting(1).url]).closed == 1)
        #expect(try app.queue() == [1])
        try store.savePostings([], source: source, complete: true, stillOpen: [posting(2).url])
        #expect(try app.queue() == [2])
    }

    @Test func rating() async throws {
        let first = try app.accepted(1), second = try app.accepted(2)
        #expect(try app.needing(.rate) == [second, first])
        #expect(try store.rate(first, fit: 4, by: .agent, reason: "Wants Rust").fit == 4)
        #expect(try app.needing(.rate) == [second])
        try store.rate(second, fit: 2, by: .user)
        await expectRefused("already rated") { try store.rate(second, fit: 5, by: .agent) }
        await expectRefused("1 to 5") { try store.rate(second, fit: 6, by: .user) }
        var query = JobQuery()
        query.sort = .fit
        #expect(try app.queue(query) == [2, 1])
        query.minFit = 3
        #expect(try app.queue(query) == [1])
        // Reading the posting again, or moving the job to another list, keeps its rating.
        try store.savePostings([posting(1, description: "New text")])
        try store.judge(first, accept: false, by: .user)
        #expect(try store.job(first).fit == 4)
    }

    @Test func everyJobIsInOneStage() async throws {
        func stages(of n: Int) throws -> [JobStage] {
            try JobStage.allCases.filter { stage in
                var query = JobQuery(.all)
                query.stage = stage
                return try app.queue(query).contains(n)
            }
        }
        func counts() throws -> [JobStage: Int] { try store.jobsPerStage() }
        let source = try store.addSource(url: "https://jobs.lever.co/acme").id
        try store.savePostings([posting(1), posting(2, rejection: "Outside the US"), posting(3), posting(4)], source: source, complete: true)
        #expect(try stages(of: 1) == [.found] && stages(of: 2) == [.notInterested])
        let job = try app.id(1)
        try store.rate(job, fit: 2, by: .agent)
        #expect(try stages(of: 1) == [.badFit])
        try store.rate(job, fit: 3, by: .agent)
        #expect(try stages(of: 1) == [.rated])
        // A job that was picked stays where it is until it has a resume.
        try store.judge(job, accept: true, by: .user)
        #expect(try stages(of: 1) == [.rated])
        try app.makeResume(job, nil)
        #expect(try stages(of: 1) == [.resumeMade])
        try app.screen(job, .improve)
        #expect(try stages(of: 1) == [.resumeNeedsWork])
        try app.makeResume(job)
        #expect(try stages(of: 1) == [.screened])
        try store.sendBackResume(job: job, feedback: "Shorter")
        #expect(try stages(of: 1) == [.resumeNeedsWork])
        try app.makeResume(job)
        try await app.prepare(job, missing: [notice])
        #expect(try stages(of: 1) == [.needsAttention])
        let draft = try await app.prepare(job)
        #expect(try stages(of: 1) == [.toApprove])
        try store.approve([.init(draft)])
        #expect(try stages(of: 1) == [.approved])
        #expect(try counts() == [.found: 2, .notInterested: 1, .approved: 1])
        var query = JobQuery(.all)
        query.stage = .approved
        #expect(try app.queue(query) == [1])
        // Sending it stopped halfway, so the user has to check.
        try app.sql("UPDATE drafts SET state = 'sending', started_at = ?", [store.now.micros])
        #expect(try stages(of: 1) == [.approved])
        app.wait(31 * 60)
        #expect(try stages(of: 1) == [.needsAttention])

        let application = try store.addApplication(job: job).id
        #expect(try stages(of: 1) == [.applied])
        try store.changeApplication(application, outcome: .withdrawn)
        #expect(try stages(of: 1) == [.withdrawn])
        try store.changeApplication(application, outcome: .noInterview)
        #expect(try stages(of: 1) == [.noInterview])
        try store.changeApplication(application, stage: .phoneScreen, outcome: .interviewing)
        #expect(try stages(of: 1) == [.interview])
        for (outcome, stage) in [(Outcome.offer, JobStage.offer), (.withdrawn, .withdrawn), (.noOffer, .noOffer)] {
            try store.changeApplication(application, outcome: outcome)
            #expect(try stages(of: 1) == [stage])
        }
        // Taken down before anything was decided. An application stays.
        try store.savePostings([posting(4)], source: source, complete: true)
        #expect(try stages(of: 3) == [.notInterested])
        #expect(try counts() == [.found: 1, .notInterested: 2, .noOffer: 1])
    }

    @Test func itStaysFastWithManyJobs() throws {
        try store.savePostings((1...20_000).map { posting($0, title: "Engineer \($0)", company: "Company \($0 % 3000)", score: $0 % 5) })
        let clock = ContinuousClock()
        let time = try clock.measure {
            _ = try store.jobs(JobQuery(.new))
            _ = try store.jobsPerStage()
            _ = try store.stats()
        }
        #expect(time < .seconds(3), "\(time)")
    }
}
