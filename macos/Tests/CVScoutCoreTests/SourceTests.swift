import Foundation
import Testing

@testable import CVScoutCore

struct SourceTests {
    let app: Installation
    var store: Store { app.store }

    init() throws { app = try Installation() }

    private func acme() throws -> Source { try store.addSource(url: "https://jobs.lever.co/acme") }
    private func read() throws -> Source {
        let source = try acme()
        return try store.setReader(source.id, url: source.url, feed: "lever", board: "acme")
    }
    private func due(_ reader: SourceReader = .finder, hours: Double = 6) throws -> [String] {
        try store.dueSources(for: reader, every: hours * 3600).items.map(\.name)
    }
    private func boards(_ feed: String = "lever") throws -> [String] { try store.dueCandidates(feeds: [feed]).items.map(\.board) }
    private func candidate(_ board: String) throws -> Int64 { try #require(try store.dueCandidates(feeds: ["lever"]).items.first { $0.board == board }).id }

    @Test func canBeAddedChangedAndRemoved() async throws {
        let source = try store.addSource(url: "www.ford.com/jobs")
        #expect(source.name == "Ford" && source.reader == .detect && source.url == "https://www.ford.com/jobs")
        await expectRefused("already on the list") { try store.addSource(url: "https://www.ford.com/jobs/") }
        await expectRefused { try store.addSource(url: "javascript:alert(1)") }

        let changed = try store.changeSource(source.id, .init(name: "Ford Motor", url: "https://jobs.lever.co/ford", enabled: false))
        #expect(changed.reader == .detect && changed.name == "Ford Motor" && !changed.enabled)
        await expectRefused("paused") { try store.requestCheck(source.id) }
        #expect(try store.changeSource(source.id, .init(reader: .agent)).reader == .agent)
        _ = try acme()
        await expectRefused("already on the list") { try store.changeSource(source.id, .init(url: "https://jobs.lever.co/acme")) }

        try store.removeSource(source.id)
        #expect(try store.sources().map(\.name) == ["Acme"])
        await expectRefused("No such source") { try store.removeSource(source.id) }
        await expectRefused("No such source") { try store.requestCheck(source.id) }
    }

    @Test func theListIsSortedAndFiltered() throws {
        let acme = try read()
        let ford = try store.addSource(url: "https://www.ford.com/jobs", name: "ford", industry: "Cars")
        let zoe = try store.addSource(url: "https://zoe.com/jobs", name: "Zoë", kind: .board, industry: "Art")
        try store.setReader(zoe.id, url: zoe.url, feed: nil, board: nil)
        try store.finishCheck(acme.id)
        let all = try store.sources()
        func names(_ column: SourceOrder.Column, turned: Bool = false) -> [String] {
            var order = SourceOrder(column)
            if turned { order.order = order.order == .forward ? .reverse : .forward }
            return all.sorted(using: order).map(\.name)
        }
        #expect(names(.name) == ["Acme", "ford", "Zoë"] && names(.name, turned: true) == ["Zoë", "ford", "Acme"])
        #expect(names(.industry) == ["Zoë", "ford", "Acme"] && names(.industry, turned: true) == ["ford", "Zoë", "Acme"])
        #expect(names(.checked) == ["Acme", "ford", "Zoë"] && names(.checked, turned: true) == ["Acme", "ford", "Zoë"])
        #expect(names(.kind) == ["Acme", "ford", "Zoë"] && names(.readBy) == ["Zoë", "ford", "Acme"])
        #expect(all.sorted(using: SourceOrder(.name)).map(\.readBy) == ["Lever feed", "Finding out", "AI agent"])
        #expect(all.sorted(using: SourceOrder(.name)).map(\.awaitsFinder) == [false, true, false])
        #expect(ford.shortURL == "ford.com/jobs")

        var filter = SourceFilter()
        filter.search = " FORD.com "
        #expect(filter(all).map(\.name) == ["ford"])
        filter.search = ""
        filter.readBy = "AI agent"
        #expect(filter(all).map(\.name) == ["Zoë"])
        filter.industry = "gone"
        filter.forget(whatIsNotIn: all)
        #expect(filter.readBy == "AI agent" && filter.industry == nil)
    }

    @Test func theFinderDecidesWhoReadsASource() async throws {
        let source = try acme()
        #expect(try due() == ["Acme"] && due(.agent) == [])
        await expectRefused("changed") { try store.setReader(source.id, url: "https://old.com", feed: "lever", board: "acme") }
        await expectRefused("both") { try store.setReader(source.id, url: source.url, feed: "lever", board: nil) }
        #expect(try store.setReader(source.id, url: source.url, feed: "lever", board: "acme").reader == .finder)
        try store.finishCheck(source.id, error: "Down")
        #expect(try store.sources()[0].lastError == "Down" && due() == [])
        #expect(try store.finderProgress().problems.map(\.problem) == ["Down"])
        try store.requestCheck(source.id)
        #expect(try due() == ["Acme"])

        try store.changeSource(source.id, .init(reader: .detect))
        #expect(try store.setReader(source.id, url: source.url, feed: nil, board: nil).reader == .agent)
        #expect(try due() == [] && due(.agent) == ["Acme"])
    }

    @Test func dueSourcesFollowTheInterval() throws {
        try store.finishCheck(read().id)
        app.wait(7 * 3600)
        #expect(try due(hours: 6) == ["Acme"] && due(hours: 8) == [] && due(hours: 0) == [])
    }

    @Test func nothingIsSearchedBeforeTheSetUp() throws {
        let app = try Installation(isSetUp: false)
        try app.store.addSource(url: "https://jobs.lever.co/acme")
        try app.store.addCandidates([.init(feed: "lever", board: "zeta")])
        #expect(try app.store.dueSources(for: .finder).items.isEmpty && app.store.dueCandidates(feeds: ["lever"]).items.isEmpty)
        try app.store.saveDocument(.relevantJobs, text: "# Nursing")
        #expect(try app.store.dueSources(for: .finder).items.count == 1 && app.store.dueCandidates(feeds: ["lever"]).items.count == 1)
    }

    @Test func aCompanyWithAMatchBecomesASource() throws {
        #expect(try store.changeProfile { $0.industries = [" Space ", "space", ""] }.industries == ["space"])
        #expect(
            try store.addCandidates([
                .init(feed: "lever", board: "Acme", name: "Acme Inc."), .init(feed: "lever", board: "zeta"),
                .init(feed: "lever", board: "orbit", industry: "space"), .init(feed: "lever", board: "dead"), .init(feed: "lever", board: "ZETA"),
            ]) == 4)
        #expect(try store.addCandidates([.init(feed: "lever", board: "zeta", name: "Zeta")], searched: true) == 0)
        let totals = try store.candidateTotals()
        #expect(totals.known == 4 && totals.unchecked == 4 && totals.added == 0 && totals.lastSearchAt != nil)
        #expect(try boards().first == "orbit" && boards("ashby") == [])

        func check(_ board: String, matches: Int = 0, gone: Bool = false) throws -> Source? {
            try store.finishCandidate(candidate(board), url: "https://jobs.lever.co/\(board)", matches: matches, gone: gone)
        }
        let acme = try #require(try check("Acme", matches: 2))
        #expect(acme.name == "Acme Inc." && acme.imported && acme.reader == .finder && acme.board == "Acme" && acme.industry == nil)
        #expect(try check("zeta") == nil)
        #expect(try check("dead", gone: true) == nil)
        #expect(try check("orbit")?.name == "Orbit")
        #expect(try boards() == [])

        // One without a match is looked at again after a month. One that the user removed doesn't come back.
        try store.removeSource(acme.id)
        app.wait(31 * day)
        #expect(try boards() == ["zeta"])
    }

    @Test func onlyTheIndustriesSomeoneLikesAreFavored() throws {
        try store.addCandidates([.init(feed: "lever", board: "plain"), .init(feed: "lever", board: "orbit", industry: "space")])
        #expect(try boards() == ["plain", "orbit"])
        try store.changeProfile { $0.industries = ["space"] }
        #expect(try boards() == ["orbit", "plain"])
        try store.changeProfile { $0.industries = ["healthcare"] }
        #expect(try store.finishCandidate(candidate("orbit"), url: "https://jobs.lever.co/orbit", matches: 0) == nil)
        // It was just looked at, but not for the titles that are wanted now.
        #expect(try boards() == ["plain"])
        try store.changeProfile { $0.jobTitles = ["Nurse"] }
        #expect(try Set(boards()) == ["orbit", "plain"])
        try store.changeProfile { $0.findCompanies = false }
        #expect(try boards() == [])
    }

    @Test func aKnownSourceOnlyGainsTheIndustry() throws {
        let source = try read()
        try store.addCandidates([.init(feed: "lever", board: "ACME", industry: "defense")])
        #expect(try store.finishCandidate(candidate("ACME"), url: "https://jobs.lever.co/ACME", matches: 1) == nil)
        let now = try store.sources()
        #expect(now.count == 1 && now[0].industry == "defense" && !now[0].imported)
        #expect(try store.changeSource(source.id, .init(industry: "")).industry == nil)
    }

    private func imported() throws -> Source {
        try store.addCandidates([.init(feed: "lever", board: "acme")])
        return try #require(try store.finishCandidate(candidate("acme"), url: "https://jobs.lever.co/acme", matches: 1))
    }

    @Test func importedSitesKeepOnlyWhatMatters() throws {
        let source = try imported()
        let old = Date.now.addingTimeInterval(-40 * day)
        var counts = try store.savePostings(
            [
                posting(1, postedAt: .now), posting(2, postedAt: old), posting(3, description: nil, rejection: "Not a software title"),
                posting(4, rejection: "Outside the US"), posting(5),
            ], source: source.id, complete: true, listed: 5)
        #expect(counts.added == 3 && counts.skipped == 2)
        #expect(try store.source(source.id).listed == 5)
        // A saved job that gets old, or stops fitting, is still updated.
        counts = try store.savePostings(
            [posting(1, postedAt: old), posting(5, description: nil, rejection: "Pays too little")], source: source.id, complete: true)
        #expect(counts.updated == 2 && counts.closed == 1)
        #expect(try app.queue() == [1])
    }

    @Test func importedSitesAreReadLessOftenAndPauseWhenGone() throws {
        let source = try imported()
        try store.finishCheck(source.id)
        app.wait(7 * 3600)
        #expect(try due() == [])
        app.wait(18 * 3600)
        #expect(try due() == ["Acme"])
        try store.finishCheck(source.id, error: "No such board", gone: true)
        #expect(try !store.source(source.id).enabled)
    }

    @Test func onlyChangesThatMatterToTheFinderStartIt() throws {
        try store.finishCheck(read().id)
        try store.changeProfile { ($0.notes, $0.desiredSalary) = ("x", 1) }
        #expect(try due() == [])
        try store.changeProfile { $0.payMin = 1 }
        #expect(try due() == ["Acme"])
    }

    @Test func searching() throws {
        try store.addSource(url: "https://a.com", name: "Zeta Bank", industry: "Finance")
        try store.addSource(url: "https://b.com", name: "beta")
        #expect(try store.sources().map(\.name) == ["beta", "Zeta Bank"])
        #expect(try store.searchSources("FINANCE").items.map(\.name) == ["Zeta Bank"])
        #expect(try store.searchSources(limit: 1).total == 2)
    }
}
