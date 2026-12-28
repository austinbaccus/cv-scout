import CVScoutCore
import Foundation
import Synchronization

/// The finder: step 1 of finding jobs.
///
/// It reads the job sites that are due and have a public feed, and hands over the postings. Every site is read again after some hours,
/// and new sites, and ones someone asked for, within seconds. In between, it looks at the boards of companies nobody added, and reports
/// the ones with matching jobs. It keeps nothing of its own, so it can stop at any time and carry on at the next start.
public final class Finder: Sendable {
    /// What it did, for the log. Never the names of sites or jobs, because those say something about the user.
    public typealias Report = @Sendable (String) -> Void

    private static let atOnce = 4
    private static let pause: TimeInterval = 10
    private static let day: TimeInterval = 86_400
    private static let oldest = 30 * day
    private static let searchInterval = 30 * day

    /// How often a site is read.
    public static let interval: TimeInterval = 6 * 3600

    private let store: Store
    private let web: Web
    private let interval: TimeInterval
    private let companies: URL?
    private let report: Report
    private let clock: Clock
    private let paces: Paces

    private struct State {
        var knowsShipped = false
        var nextSearch = Date.distantPast
        /// How often a board's server refused to answer.
        var refusals: [Int64: Int] = [:]
    }
    private let state = Mutex(State())

    /// `companies` is the table of company boards that comes with the app.
    public convenience init(
        store: Store, companies: URL?, web: Web = .live(), interval: TimeInterval = Finder.interval, report: @escaping Report = { _ in }
    ) {
        self.init(store: store, companies: companies, web: web, interval: interval, report: report, clock: .real)
    }

    init(
        store: Store, companies: URL?, web: Web, interval: TimeInterval = Finder.interval, report: @escaping Report = { _ in }, clock: Clock
    ) {
        (self.store, self.companies, self.web, self.interval, self.report, self.clock) = (store, companies, web, interval, report, clock)
        paces = Paces(clock: clock)
    }

    /// Works until the task is cancelled.
    public func run() async {
        // The systems that have to be asked slowly get a loop of their own, so the others don't wait for them.
        async let quick: Void = loop(.quick)
        async let slow: Void = loop(.slow)
        _ = await (quick, slow)
    }

    enum Kind {
        case quick, slow

        var feeds: [String] { self == .quick ? Feeds.quick : Feeds.slow }
        /// How much it takes on between two looks for something more urgent.
        var helping: Int { self == .quick ? 40 : 4 }
    }

    private func loop(_ kind: Kind) async {
        var isWell = true
        while !Task.isCancelled {
            var done = 0
            do {
                done = try await readSources(kind)
                done += try await lookForCompanies(kind)
                isWell = true
            } catch {
                // Said once, or it would fill the log while this Mac isn't connected.
                if isWell, !Task.isCancelled { report("The finder has to wait: \(Self.reason(error))") }
                isWell = false
            }
            try? await clock.sleep(done > 0 && isWell ? 1 : Self.pause)
        }
    }

    /// A problem's own words only when they were written here. Others can have names in them.
    private static func reason(_ error: any Error) -> String {
        error as? SiteProblem == .offline ? "This Mac isn't connected to the internet" : "\(type(of: error))"
    }

    // MARK: - Sources

    /// Reads some of the sources that are due, those the user chose first. Returns how many.
    @discardableResult
    func readSources(_ kind: Kind) async throws -> Int {
        let work = try store.dueSources(for: .finder, every: interval)
        let due = work.items.filter { Feeds.slow.contains($0.feed ?? "") == (kind == .slow) }.prefix(kind.helping)
        guard !due.isEmpty else { return 0 }
        let filter = Filter(try store.profile())
        try await each(due) { try await self.read($0, filter, work.dataID) }
        report("The finder read \(due.count) \(due.count == 1 ? "site" : "sites")")
        return due.count
    }

    private func read(_ source: Source, _ filter: Filter, _ data: Store.DataID) async throws {
        do {
            var source = source
            if source.reader == .detect {
                let board = try await Feeds.detect(source.url, web)
                source = try store.setReader(source.id, url: source.url, feed: board?.feed, board: board?.board, from: data)
                // The other loop reads this one.
                if let board, Feeds.slow.contains(board.feed) { return }
            }
            // A site without a feed is for an agent.
            guard let feed = source.feed, let name = source.board else { return }
            let board = Feeds.Board(feed: feed, board: name)
            do {
                try await save(source, board, filter, data)
            } catch let problem as SiteProblem where problem != .offline {
                var isGone = false
                if case .noSuchBoard = problem { isGone = true }
                try store.finishCheck(source.id, error: problem.localizedDescription, gone: isGone, from: data)
            }
        } catch is Problem {
            // The source was changed or removed while it was being read, or other data was imported. It's handed out again if it's due.
        } catch let error where error is CancellationError || error as? SiteProblem == .offline {
            throw error
        } catch {
            try Task.checkCancellation()
            report("The finder couldn't save what it read: \(Self.reason(error))")
            // It waits for its next turn, or it would be tried again and again.
            try? store.finishCheck(source.id, error: "The jobs on this site couldn't be saved", from: data)
        }
    }

    private func save(_ source: Source, _ board: Feeds.Board, _ filter: Filter, _ data: Store.DataID) async throws {
        var found: Searched.Result
        if Feeds.slow.contains(board.feed) {
            let saved = try store.savedPostings(of: source.id, from: data).map { ($0.url, matters: $0.open && $0.status != .rejected) }
            let site = try await Searched.site(board, web, paces, now: store.now)
            found = try await Searched.read(site, saved: saved, filter: filter, since: source.imported ? store.now.addingTimeInterval(-Self.oldest) : nil)
            found.postings = found.postings.map { filter.judged($0, industry: source.industry) }
        } else {
            let postings = try await Feeds.linkedToOwnSite(try await Feeds.read(board, web), board, site: source.url, web)
            found = Searched.Result(postings: postings.map { filter.judged($0, industry: source.industry) }, listed: postings.count)
            if source.imported {
                // The records leave these out when they come without their text.
                for place in found.postings.indices where found.postings[place].rejection != nil { found.postings[place].description = nil }
            }
        }
        // Quitting halfway through may not look like an empty site.
        try Task.checkCancellation()
        try store.savePostings(
            found.postings, source: source.id, complete: true, stillOpen: found.stillOpen, listed: found.listed, from: data)
        try store.finishCheck(source.id, from: data)
    }

    // MARK: - Companies nobody added

    /// Learns of new boards when it's time, then checks some of the known ones. Returns how many it checked.
    @discardableResult
    func lookForCompanies(_ kind: Kind) async throws -> Int {
        if kind == .quick {
            try learnShipped()
            try await searchTheWeb()
        }
        let work = try store.dueCandidates(feeds: kind.feeds, limit: kind.helping)
        guard !work.items.isEmpty else { return 0 }
        let filter = Filter(try store.profile())
        try await each(work.items[...]) { try await self.check($0, filter, work.dataID) }
        return work.items.count
    }

    private func learnShipped() throws {
        guard !state.withLock(\.knowsShipped) else { return }
        if let companies {
            try learn(Discover.boards(inTable: try String(contentsOf: companies, encoding: .utf8)))
        }
        state.withLock { $0.knowsShipped = true }
    }

    /// In parts, so that the window never waits long to save something of its own.
    private func learn(_ boards: [FoundBoard], searched: Bool = false) throws {
        var added = 0
        for start in stride(from: 0, to: boards.count, by: 2000) {
            let end = min(start + 2000, boards.count)
            added += try store.addCandidates(Array(boards[start..<end]), searched: searched && end == boards.count)
        }
        if added > 0 { report("The finder learned of \(added) companies") }
    }

    private func searchTheWeb() async throws {
        let now = store.now
        // Nobody asked for companies yet, or they don't want any.
        guard now >= state.withLock(\.nextSearch), try store.wantsCompanies() else { return }
        if let last = try store.candidateTotals().lastSearchAt, last.addingTimeInterval(Self.searchInterval) > now {
            state.withLock { $0.nextSearch = last.addingTimeInterval(Self.searchInterval) }
            return
        }
        do {
            let boards = try await Discover.searchTheWeb(web)
            state.withLock { $0.nextSearch = now.addingTimeInterval(Self.day) }
            try learn(boards, searched: true)
        } catch let error where error is CancellationError || error as? SiteProblem == .offline {
            throw error
        } catch {
            try Task.checkCancellation()
            state.withLock { $0.nextSearch = now.addingTimeInterval(Self.day) }
            report("The finder couldn't search the web for companies, and tries again tomorrow: \(Self.reason(error))")
        }
    }

    /// Sees whether a company has a matching job. A problem leaves it for its next turn, a month later.
    private func check(_ candidate: Candidate, _ filter: Filter, _ data: Store.DataID) async throws {
        let board = Feeds.Board(feed: candidate.feed, board: candidate.board)
        let oldest = store.now.addingTimeInterval(-Self.oldest)
        var (matches, name, isGone) = (0, String?.none, false)
        do {
            if Feeds.slow.contains(board.feed) {
                (matches, name) = try await Searched.peek(
                    try await Searched.site(board, web, paces, now: store.now), filter: filter, since: oldest)
            } else {
                let postings = try await Feeds.read(board, web).filter { filter.fits($0, since: oldest) }
                (matches, name) = (postings.count, postings.lazy.compactMap(\.company).first)
            }
        } catch SiteProblem.noSuchBoard {
            isGone = true
        } catch SiteProblem.busy {
            // Tried again soon, but not forever, or a few such boards would keep the others waiting.
            let refusals = state.withLock { state in
                state.refusals[candidate.id, default: 0] += 1
                return state.refusals[candidate.id]!
            }
            if refusals < 3 { return }
        } catch let problem as SiteProblem where problem != .offline {
            // Nothing to say about it: the user never saw this company.
        }
        do {
            try store.finishCandidate(candidate.id, url: Feeds.address(of: board), matches: matches, name: name, gone: isGone, from: data)
        } catch is Problem {
            // Other data was imported in the meantime, or the board's name makes no address.
        }
    }

    /// Does something with each item, a few at a time. Stops at the first error.
    private func each<Item: Sendable>(_ items: ArraySlice<Item>, _ work: @escaping @Sendable (Item) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (number, item) in items.enumerated() {
                if number >= Self.atOnce { try await group.next() }
                try Task.checkCancellation()
                group.addTask { try await work(item) }
            }
            try await group.waitForAll()
        }
    }
}
