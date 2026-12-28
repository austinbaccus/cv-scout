import CVScoutCore
import Foundation

/// Time for the finder. Tests use a pretend one, so they don't have to wait.
struct Clock: Sendable {
    /// Seconds since some moment. It never goes back.
    var now: @Sendable () -> TimeInterval
    var sleep: @Sendable (TimeInterval) async throws -> Void

    static let real: Clock = {
        let start = ContinuousClock.now
        return Clock(
            now: { (ContinuousClock.now - start) / .seconds(1) },
            sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) })
    }()
}

/// Keeps requests to one server apart, whichever task makes them.
///
/// Workday doesn't say how fast it may be asked, and refuses for a minute after too much. In tests it allowed 5 to 8 requests a minute,
/// counted over all companies on a server. So the finder slows down each time it's refused, and only slowly speeds up again.
actor Pace {
    /// How long to leave a server alone after it said "too many requests".
    static let pause = 65.0
    private static let slowest = 30.0

    private let fastest: Double
    private(set) var seconds: Double
    private var next = 0.0
    private(set) var closedUntil = 0.0
    private let clock: Clock

    init(_ seconds: Double, clock: Clock) {
        fastest = seconds
        self.seconds = seconds
        self.clock = clock
    }

    func wait() async throws {
        while true {
            let turn = max(next, closedUntil, clock.now())
            next = turn + seconds
            try await clock.sleep(max(0, turn - clock.now()))
            // The server may have refused another request during the sleep. Then this one waits too.
            if turn >= closedUntil { return }
        }
    }

    func allowed() { seconds = max(fastest, seconds * 0.998) }

    func refused() {
        // Requests that were already on their way are refused too, and count once.
        if closedUntil <= clock.now() { seconds = min(Self.slowest, max(seconds, 0.1) * 2) }
        closedUntil = clock.now() + Self.pause
        next = closedUntil
    }
}

/// The paces of all servers.
actor Paces {
    private let clock: Clock
    private var workday: [Substring: Pace] = [:]
    let smartRecruiters: Pace

    init(clock: Clock) {
        self.clock = clock
        smartRecruiters = Pace(0.25, clock: clock)
    }

    /// Of a Workday server, such as "wd1". Many companies share one.
    func workday(_ server: Substring) -> Pace {
        if let pace = workday[server] { return pace }
        let pace = Pace(12, clock: clock)
        workday[server] = pace
        return pace
    }
}

/// A site whose list leaves out the text of each posting. Big employers have thousands there, so it's searched for software jobs, and
/// only the postings whose title fits are opened.
protocol SearchedSite {
    static var pageSize: Int { get }
    static var mostPages: Int { get }
    /// Per read. The rest is for the next ones.
    static var mostOpened: Int { get }

    /// What a posting is called here, however its address is written.
    func key(_ url: String) -> String?
    /// One page of results, and how many there are in all.
    mutating func page(_ search: String, _ number: Int) async throws -> (postings: [Posting], total: Int)
    /// A posting with everything in it, or nil if it's gone.
    func open(_ key: String) async throws -> Posting?
}

/// A request to a site that has to be asked slowly. nil when there's nothing at the address.
private func ask(_ web: Web, _ pace: Pace, _ url: String, post body: [String: Any]? = nil) async throws -> JSON? {
    let sent = try body.map { try JSONSerialization.data(withJSONObject: $0) }
    var headers = ["Accept": "application/json"]
    if sent != nil { headers["Content-Type"] = "application/json" }
    for _ in 0..<3 {
        try await pace.wait()
        let answer = try await web.ask(url, method: sent == nil ? "GET" : "POST", headers: headers, body: sent, timeout: 30)
        if answer.status == 429 {
            await pace.refused()
            continue
        }
        await pace.allowed()
        if answer.status == 404 || answer.status == 410 { return nil }
        if answer.isError { throw SiteProblem.failed("The site answered with error \(answer.status)") }
        guard let data = try? JSON(answer.body) else { throw SiteProblem.failed("The site sent something unexpected") }
        return data
    }
    throw SiteProblem.busy
}

struct Workday: SearchedSite {
    static let pageSize = 20  // Asking for more returns an empty list.
    static let mostPages = 5
    static let mostOpened = 12  // Workday is slow, and only twelve jobs of a company are up for review at a time.

    private let web: Web
    private let pace: Pace
    private let home: String
    private let api: String
    private let ownPath: Pattern
    private var filters: [String: [String]]?
    private let now: Date

    /// `board` is the tenant, its data center and the name of the site, such as "selinc.wd1/SEL".
    init(_ board: String, _ web: Web, _ paces: Paces, now: Date) async throws {
        let parts = board.split(separator: "/", omittingEmptySubsequences: false)
        let host = parts[0].split(separator: ".", maxSplits: 1)
        guard parts.count == 2, host.count == 2, !parts[1].isEmpty else { throw SiteProblem.failed("“\(board)” isn't a Workday site") }
        self.web = web
        self.now = now
        pace = await paces.workday(host[1])
        home = Self.home(board)
        api = "https://\(parts[0]).myworkdayjobs.com/wday/cxs/\(host[0])/\(parts[1])"
        ownPath = Pattern("/\(Pattern.escaped(String(parts[1])))(/job/.+?)(?:/apply.*)?$")
    }

    static func home(_ board: String) -> String {
        let parts = board.split(separator: "/", maxSplits: 1)
        return "https://\(parts.first ?? "").myworkdayjobs.com/\(parts.dropFirst().first ?? "")"
    }

    func key(_ url: String) -> String? {
        let path = url.prefix { $0 != "?" }
        return ownPath.first(in: String(path))?[1].map(String.init)
    }

    mutating func page(_ search: String, _ number: Int) async throws -> (postings: [Posting], total: Int) {
        var data = try await results(search, number)
        if filters == nil {
            let found = Self.usFilter(data["facets"].items)
            filters = found
            if !found.isEmpty { data = try await results(search, number) }
        }
        let postings = try data.neededList("jobPostings").compactMap { job -> Posting? in
            guard let path = job["externalPath"].text, let title = job["title"].text else { return nil }
            let place = job["locationsText"].text
            return Posting(
                url: home + path, title: title,
                // "3 Locations" doesn't say where.
                location: place.flatMap { Self.severalPlaces.isIn($0) ? nil : $0 }, postedAt: Self.posted(job["postedOn"].text, now: now))
        }
        return (postings, data["total"].whole ?? 0)
    }

    private func results(_ search: String, _ number: Int) async throws -> JSON {
        let body: [String: Any] = [
            "appliedFacets": filters ?? [:], "limit": Self.pageSize, "offset": number * Self.pageSize, "searchText": search,
        ]
        guard let data = try await ask(web, pace, "\(api)/jobs", post: body) else {
            throw SiteProblem.noSuchBoard("Workday has no site at \(home)")
        }
        return data
    }

    func open(_ key: String) async throws -> Posting? {
        guard let data = try await ask(web, pace, api + key) else { return nil }
        let job = data["jobPostingInfo"]
        let text = HTML.text(job["jobDescription"].text ?? "")
        let country = job["jobRequisitionLocation"]["country"]["descriptor"].text ?? job["country"]["descriptor"].text
        let places = ([job["location"]] + job["additionalLocations"].items).compactMap(\.text).unique
        var location = places.joined(separator: "; ").orNil
        if let country, location?.lowercased().contains(country.lowercased()) != true {
            location = location.map { "\($0), \(country)" } ?? country
        }
        let pay = Pay(in: text)
        let remote = job["remoteType"].text?.lowercased()
        return Posting(
            url: home + key, title: try job.needed("title"),
            company: data["hiringOrganization"]["name"].text.flatMap { Self.companyNumber.replaced(in: $0, with: "").orNil }, location: location,
            workplace: remote.map { $0.contains("hybrid") || $0.contains("flex") ? .hybrid : $0.contains("remote") ? .remote : .onsite },
            payMin: pay?.low, payMax: pay?.high, description: text.orNil, applyUrl: "\(home)\(key)/apply",
            postedAt: Feeds.day(job["startDate"].text))
    }

    private static let severalPlaces = Pattern(#"^\d+ Locations?$"#, exact: true)
    private static let companyNumber = Pattern(#"^[\d\s-]+"#)
    private static let daysAgo = Pattern(#"(\d+)(\+?) days? ago"#)
    /// Workday uses the same id for a country at every company.
    static let usID = "bc33aa3152ec42d4995f4791a106ed09"

    /// The site's own country filter set to the US. Without one, the finder's filter goes by the place's name.
    private static func usFilter(_ facets: [JSON]) -> [String: [String]] {
        for facet in facets {
            let values = facet["values"].items
            if let name = facet["facetParameter"].text, values.contains(where: { $0["id"].text == usID }) { return [name: [usID]] }
            let nested = usFilter(values.filter { !$0["values"].items.isEmpty })
            if !nested.isEmpty { return nested }
        }
        return [:]
    }

    /// Workday says "Posted Today", "Posted Yesterday", "Posted 5 Days Ago" or "Posted 30+ Days Ago".
    static func posted(_ text: String?, now: Date) -> Date? {
        let text = text?.lowercased() ?? ""
        let days: Int
        if text.contains("today") {
            days = 0
        } else if text.contains("yesterday") {
            days = 1
        } else if let found = daysAgo.first(in: text), let number = found[1].flatMap({ Int($0) }) {
            days = number + (found[2] == "+" ? 1 : 0)
        } else {
            return nil
        }
        return now.addingTimeInterval(-86_400 * Double(days))
    }
}

/// `board` is the company's identifier, such as "LLNL".
struct SmartRecruiters: SearchedSite {
    static let pageSize = 100
    static let mostPages = 10
    static let mostOpened = 100

    private static let number = Pattern(#"smartrecruiters\.com/[^/]+/(\d+)"#, exact: true)
    private let web: Web
    private let pace: Pace
    private let home: String
    private let api: String

    init(_ board: String, _ web: Web, _ paces: Paces) {
        self.web = web
        pace = paces.smartRecruiters
        home = "https://jobs.smartrecruiters.com/\(board.inAddress())"
        api = "https://api.smartrecruiters.com/v1/companies/\(board.inAddress())/postings"
    }

    func key(_ url: String) -> String? { Self.number.first(in: url)?[1].map(String.init) }

    func page(_ search: String, _ number: Int) async throws -> (postings: [Posting], total: Int) {
        let query = "q=\(search.inAddress())&country=us&limit=\(Self.pageSize)&offset=\(number * Self.pageSize)"
        // A company that doesn't exist looks like one without jobs.
        guard let data = try await ask(web, pace, "\(api)?\(query)") else { return ([], 0) }
        return (try data["content"].items.map(posting), data["totalFound"].whole ?? 0)
    }

    private func posting(_ job: JSON) throws -> Posting {
        let place = job["location"]
        let parts = [place["city"].text, place["region"].text].compactMap { $0 }
        return Posting(
            url: "\(home)/\(try job.needed("id"))", title: try job.needed("name"), company: job["company"]["name"].text,
            location: place["fullLocation"].text ?? parts.joined(separator: ", ").orNil,
            workplace: place["remote"].isTrue ? .remote : place["hybrid"].isTrue ? .hybrid : nil, postedAt: Feeds.day(job["releasedDate"].text))
    }

    /// The parts of a posting, in the order the site shows them.
    private static let sections = ["companyDescription", "jobDescription", "qualifications", "additionalInformation"]

    func open(_ key: String) async throws -> Posting? {
        guard let job = try await ask(web, pace, "\(api)/\(key)"), !job["active"].isFalse else { return nil }
        var posting = try posting(job)
        let parts = job["jobAd"]["sections"].fields.sorted {
            (Self.sections.firstIndex(of: $0.name) ?? Self.sections.count) < (Self.sections.firstIndex(of: $1.name) ?? Self.sections.count)
        }
        let text = parts.compactMap { part in
            part.value["text"].text.map { "\(part.value["title"].text ?? "")\n\(HTML.text($0))".trimmed }
        }.joined(separator: "\n\n")
        let pay = Pay(in: text)
        posting.applyUrl = job["applyUrl"].text
        (posting.payMin, posting.payMax) = (pay?.low, pay?.high)
        posting.description = text.orNil
        return posting
    }
}

enum Searched {
    private static let searches = ["software engineer", "software developer", "AI engineer"]
    private static let pagesToPeekAt = 2

    static func site(_ board: Feeds.Board, _ web: Web, _ paces: Paces, now: Date) async throws -> any SearchedSite {
        if board.feed == "workday" { return try await Workday(board.board, web, paces, now: now) }
        return SmartRecruiters(board.board, web, paces)
    }

    struct Result {
        /// The ones that aren't saved yet.
        var postings: [Posting] = []
        /// The addresses of saved ones that are still up.
        var stillOpen: [String] = []
        /// How many the site lists.
        var listed = 0
    }

    /// `saved` has the saved postings, with whether each still matters. Postings from before `oldest` stay unopened.
    static func read(
        _ site: any SearchedSite, saved: [(url: String, matters: Bool)], filter: Filter, since oldest: Date? = nil
    ) async throws -> Result {
        var site = site
        let kind = type(of: site)
        var result = Result()
        var order: [String] = []
        var found: [String: Posting] = [:]
        for search in searches {
            for number in 0..<kind.mostPages {
                let page = try await site.page(search, number)
                if search == searches[0], number == 0 { result.listed = page.total }
                for posting in page.postings {
                    guard let key = site.key(posting.url) else { continue }
                    if found.updateValue(posting, forKey: key) == nil { order.append(key) }
                }
                // Results come best first, so a page without a fitting title is the last one worth reading.
                let hasFit = page.postings.contains { filter.fits(Posting(url: $0.url, title: $0.title)) }
                if !hasFit || (number + 1) * kind.pageSize >= page.total { break }
            }
        }

        let known = Set(saved.compactMap { site.key($0.url) })
        var toOpen: [(key: String, posting: Posting)] = []
        var others: [Posting] = []
        for key in order where !known.contains(key) {
            let posting = found[key]!
            let isOld = oldest.map { (posting.postedAt ?? .distantFuture) < $0 } ?? false
            if filter.fits(posting), !isOld { toOpen.append((key, posting)) } else { others.append(posting) }
        }
        // The newest first. The rest stay unknown here, so the next reads take them.
        let day = { (posting: Posting) in ((posting.postedAt ?? .distantPast).timeIntervalSince1970 / 86_400).rounded(.down) }
        let newest = toOpen.enumerated().sorted { (day($0.element.posting), -$0.offset) > (day($1.element.posting), -$1.offset) }.map(\.element)
        for (key, posting) in newest.prefix(kind.mostOpened) { result.postings.append(try await site.open(key) ?? posting) }
        result.postings += others

        // A search can leave out a posting that's still up, so only its own page tells whether it closed. An address that isn't
        // recognized here was saved by an agent, and can't be checked.
        for (url, matters) in saved {
            let isOpen: Bool
            if let key = site.key(url) {
                if found[key] != nil {
                    isOpen = true
                } else if matters {
                    isOpen = try await site.open(key) != nil
                } else {
                    isOpen = false
                }
            } else {
                isOpen = matters
            }
            if isOpen { result.stillOpen.append(url) }
        }
        return result
    }

    /// How many jobs fit on the first pages, and the company's name. 0 unless one of them still fits when it's opened.
    static func peek(_ site: any SearchedSite, filter: Filter, since oldest: Date) async throws -> (matches: Int, company: String?) {
        var site = site
        for number in 0..<pagesToPeekAt {
            let page = try await site.page(searches[0], number)
            let fitting = page.postings.filter { filter.fits($0, since: oldest) }
            for posting in fitting.prefix(3) {
                guard let key = site.key(posting.url), let opened = try await site.open(key), filter.fits(opened, since: oldest) else { continue }
                return (fitting.count, opened.company)
            }
            if (number + 1) * type(of: site).pageSize >= page.total { break }
        }
        return (0, nil)
    }
}
