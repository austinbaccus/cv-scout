import CVScoutCore
import Foundation

/// The public job feeds of Greenhouse, Lever and Ashby, which give a company's whole list. Searched.swift has Workday and SmartRecruiters.
///
/// A source is only an address. `detect` works out whether one of these feeds is behind it. Sites without one are left to an agent
/// that browses.
enum Feeds {
    /// A company's board on a hiring system.
    struct Board: Hashable, Sendable {
        var feed: String
        var board: String
    }

    /// The systems whose feed has everything, and the ones that have to be searched slowly.
    static let quick = ["greenhouse", "lever", "ashby"]
    static let slow = ["workday", "smartrecruiters"]

    private static let longestPage = 3_000_000
    private static let name = "([A-Za-z0-9][A-Za-z0-9._%-]*)"
    private static let addresses = [
        ("greenhouse", Pattern(#"(?:job-)?boards\.greenhouse\.io/embed/job_(?:board|app)(?:/js)?\?(?:[^"'\s]*&)?for=\#(name)"#, exact: true)),
        ("greenhouse", Pattern(#"boards-api\.greenhouse\.io/v1/boards/\#(name)"#, exact: true)),
        ("greenhouse", Pattern(#"\b(?:job-)?boards\.greenhouse\.io/(?!embed\b|v1\b)\#(name)"#, exact: true)),
        ("lever", Pattern(#"\bjobs\.lever\.co/\#(name)"#, exact: true)),
        ("lever", Pattern(#"\bapi\.lever\.co/v0/postings/\#(name)"#, exact: true)),
        ("ashby", Pattern(#"\bjobs\.ashbyhq\.com/\#(name)"#, exact: true)),
        ("ashby", Pattern(#"\bapi\.ashbyhq\.com/posting-api/job-board/\#(name)"#, exact: true)),
        (
            "smartrecruiters",
            Pattern(#"\b(?:jobs|careers)\.smartrecruiters\.com/(?!oneclick-ui\b|sr-jobs\b|external-referrals\b)\#(name)"#, exact: true)
        ),
        ("smartrecruiters", Pattern(#"\bapi\.smartrecruiters\.com/v1/companies/\#(name)"#, exact: true)),
        // The tenant with its data center, and the site: "selinc.wd1/SEL".
        (
            "workday",
            Pattern(
                #"\b([\w-]+\.wd\d+)\.myworkdayjobs\.com/(?:wday/cxs/[\w-]+/)?(?:[a-z]{2}-[A-Z]{2}/)?"#
                    + #"(?!wday\b|[a-z]{2}-[A-Z]{2}\b)([\w-]+)"#, exact: true)
        ),
    ]

    /// The company's own page on the system.
    static func address(of board: Board) -> String {
        let name = board.board.inAddress(keeping: "/")
        return switch board.feed {
        case "greenhouse": "https://job-boards.greenhouse.io/\(name)"
        case "lever": "https://jobs.lever.co/\(name)"
        case "ashby": "https://jobs.ashbyhq.com/\(name)"
        case "workday": Workday.home(board.board)
        default: "https://jobs.smartrecruiters.com/\(name)"
        }
    }

    /// The one board that an address or a page points to. nil if there are none or several.
    static func board(in text: String) -> Board? {
        var found = Set<Board>()
        for (feed, pattern) in addresses {
            for match in pattern.matches(in: text) {
                var name = match.dropFirst().compactMap { $0 }.joined(separator: "/")
                while name.hasSuffix(".") { name.removeLast() }
                found.insert(Board(feed: feed, board: name))
            }
        }
        return found.count == 1 ? found.first : nil
    }

    /// The board behind a site: named by its address, or linked from its page.
    static func detect(_ url: String, _ web: Web) async throws -> Board? {
        if let board = board(in: url) { return board }
        do {
            let answer = try await web.ask(url, timeout: 10)
            if answer.isError { return nil }
            if let address = answer.url?.absoluteString, let board = board(in: address) { return board }
            let page = String(decoding: answer.body.prefix(longestPage), as: UTF8.self)
            return board(in: HTML.unescaped(page).replacing("\\/", with: "/"))
        } catch SiteProblem.offline {
            throw SiteProblem.offline
        } catch is SiteProblem {
            return nil
        }
    }

    /// Everything a company lists.
    static func read(_ board: Board, _ web: Web) async throws -> [Posting] {
        let name = board.board.inAddress(keeping: "%")
        let url = switch board.feed {
        case "greenhouse": "https://boards-api.greenhouse.io/v1/boards/\(name)/jobs?content=true&pay_transparency=true"
        case "lever": "https://api.lever.co/v0/postings/\(name)?mode=json"
        case "ashby": "https://api.ashbyhq.com/posting-api/job-board/\(name)?includeCompensation=true"
        default: throw SiteProblem.failed("The finder doesn't know the system “\(board.feed)”")
        }
        let answer = try await web.ask(url, timeout: 60)
        if answer.status == 404 { throw SiteProblem.noSuchBoard("\(board.feed.capitalized) has no board called “\(board.board)”") }
        if answer.isError { throw SiteProblem.failed("The \(board.feed) feed answered with error \(answer.status)") }
        guard let data = try? JSON(answer.body) else { throw SiteProblem.failed("The \(board.feed) feed sent something unexpected") }
        return switch board.feed {
        case "greenhouse": try greenhouse(data, board.board)
        case "lever": try lever(data)
        default: try ashby(data)
        }
    }

    /// Some companies turn off their public Ashby pages and only show the jobs inside their own site.
    ///
    /// The feed still links to the pages that are off, so point to the company's site and to the form inside it instead.
    static func linkedToOwnSite(_ postings: [Posting], _ board: Board, site: String, _ web: Web) async throws -> [Posting] {
        guard board.feed == "ashby", !site.contains("ashbyhq.com"), !postings.isEmpty else { return postings }
        let page = address(of: board)
        guard try await web.ask(page, timeout: 20).status == 404, var address = URLComponents(string: site) else { return postings }
        let others = (address.queryItems ?? []).filter { $0.name != "ashby_jid" }
        return postings.map { posting in
            let id = posting.url.split(separator: "/").last.map(String.init) ?? ""
            address.queryItems = others + [URLQueryItem(name: "ashby_jid", value: id)]
            var posting = posting
            posting.url = address.string ?? posting.url
            posting.applyUrl = "\(page)/\(id)/application?embed=js"
            return posting
        }
    }

    // MARK: - One reader for each system

    private static func greenhouse(_ data: JSON, _ board: String) throws -> [Posting] {
        try data.neededList("jobs").map { job in
            let description = HTML.text(HTML.unescaped(job["content"].text ?? ""))
            let location = greenhouseLocation(job)
            let ranges = job["pay_input_ranges"].items.compactMap { range -> Pay? in
                guard range["currency_type"].text == "USD", let low = range["min_cents"].whole, let high = range["max_cents"].whole else { return nil }
                return Pay(low / 100, high / 100)
            }
            let pay = Pay(spanning: ranges) ?? Pay(in: description)
            // One type, or a list of them.
            let types = job["metadata"].items.first { $0["name"].text?.lowercased().contains("location type") == true }?["value"]
            let type = types.map { ([$0] + $0.items).compactMap(\.text).joined(separator: ", ") }
            return Posting(
                url: try job.needed("absolute_url"), title: try job.needed("title"), company: job["company_name"].text, location: location,
                workplace: Workplace(in: type) ?? Workplace(in: location), payMin: pay?.low, payMax: pay?.high, description: description,
                applyUrl: job["id"].id.map { "https://job-boards.greenhouse.io/\(board)/jobs/\($0)" },
                postedAt: day(job["first_published"].text ?? job["updated_at"].text))
        }
    }

    private static let vaguePlace = Pattern(#"^(hybrid|remote|distributed|on-?site|in-?office|n/a|location|[\s;,/])*$"#)

    /// The location, plus the office names when it only says something like "Hybrid".
    private static func greenhouseLocation(_ job: JSON) -> String? {
        let location = job["location"]["name"].text ?? ""
        let offices = job["offices"].items.compactMap { $0["name"].text }.unique
        guard !offices.isEmpty, vaguePlace.isIn(location) else { return location.orNil }
        return [location, offices.joined(separator: "; ")].filter { !$0.isEmpty }.joined(separator: ": ")
    }

    private static func lever(_ data: JSON) throws -> [Posting] {
        guard data.isList else { throw SiteProblem.failed("The lever feed sent something unexpected") }
        return try data.items.map { job in
            let categories = job["categories"]
            var places = categories["allLocations"].items.compactMap(\.text)
            if places.isEmpty { places = [categories["location"].text].compactMap { $0 } }
            var location = places.joined(separator: "; ").orNil
            if job["country"].text == "US", let place = location, !place.contains("US") { location = "\(place), US" }
            let lists = job["lists"].items.map { "\($0["text"].text ?? "")\n\(HTML.text($0["content"].text ?? ""))" }
            let description = ([job["descriptionPlain"].text] + lists + [job["additionalPlain"].text]).compactMap { $0 }.joined(separator: "\n\n")
            let salary = job["salaryRange"]
            let isYearly = salary["currency"].text == "USD" && salary["interval"].text?.contains("year") == true
            let pay = Pay(spanning: isYearly ? [Pay(salary["min"].whole ?? 0, salary["max"].whole ?? 0)] : []) ?? Pay(in: description)
            return Posting(
                url: try job.needed("hostedUrl"), title: try job.needed("text"), location: location,
                workplace: Workplace(in: job["workplaceType"].text) ?? Workplace(in: location), payMin: pay?.low, payMax: pay?.high,
                description: description, applyUrl: job["applyUrl"].text,
                postedAt: job["createdAt"].number.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
    }

    private static func ashby(_ data: JSON) throws -> [Posting] {
        try data.neededList("jobs").filter { !$0["isListed"].isFalse }.map { job in
            let location = ([job] + job["secondaryLocations"].items).compactMap(ashbyPlace).unique.joined(separator: "; ").orNil
            let description = job["descriptionPlain"].text ?? HTML.text(job["descriptionHtml"].text ?? "")
            let parts = job["compensation"]["compensationTiers"].items.flatMap { $0["components"].items }
            let ranges = parts.compactMap { part -> Pay? in
                guard part["compensationType"].text == "Salary", part["currencyCode"].text == "USD", part["interval"].text?.contains("YEAR") == true,
                    let low = part["minValue"].whole, let high = part["maxValue"].whole
                else { return nil }
                return Pay(low, high)
            }
            let pay = Pay(spanning: ranges) ?? Pay(in: description)
            return Posting(
                url: try job.needed("jobUrl"), title: try job.needed("title"), location: location,
                workplace: Workplace(in: job["workplaceType"].text) ?? (job["isRemote"].isTrue ? .remote : Workplace(in: location)),
                payMin: pay?.low, payMax: pay?.high, description: description, applyUrl: job["applyUrl"].text,
                postedAt: day(job["publishedAt"].text))
        }
    }

    /// The location with its country, because "Remote" or "HQ" alone doesn't say which.
    private static func ashbyPlace(_ item: JSON) -> String? {
        guard let name = item["location"].text else { return nil }
        let country = item["address"]["postalAddress"]["addressCountry"].text ?? item["address"]["addressCountry"].text
        guard let country, !name.lowercased().contains(country.lowercased()) else { return name }
        return "\(name), \(country)"
    }

    /// A moment, or the start of a day, as these sites write it.
    static func day(_ text: String?) -> Date? {
        guard let text else { return nil }
        for style in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle(), .iso8601.year().month().day()] {
            if let date = try? style.parse(text) { return date }
        }
        return nil
    }
}

/// Yearly pay in dollars.
struct Pay: Equatable {
    var low: Int
    var high: Int

    init(_ low: Int, _ high: Int) { (self.low, self.high) = (low, high) }

    /// From the lowest to the highest of several ranges. nil if none of them makes sense.
    init?(spanning ranges: [Pay]) {
        let ranges = ranges.filter { 0 < $0.low && $0.low <= $0.high }
        guard let low = ranges.map(\.low).min(), let high = ranges.map(\.high).max() else { return nil }
        self.init(low, high)
    }

    private static let range = Pattern(
        #"\$\s?(\d{2,3}(?:,\d{3})|\d{2,3}(?:\.\d+)?\s?[kK])(?:\.00)?(?:\s*USD)?\s*(?:-|–|—|to|and)\s*(?:USD\s*)?"#
            + #"\$?\s?(\d{2,3}(?:,\d{3})|\d{2,3}(?:\.\d+)?\s?[kK])\b"#, exact: true)
    private static let otherDollars = Pattern("(CA|C|A|AU|NZ|S|HK)$", exact: true)

    /// A range written in a text, such as "$150,000 - $190,000".
    init?(in text: String) {
        self.init(
            spanning: Self.range.matches(in: text).compactMap { match in
                // CA$, A$ and other dollars.
                if Self.otherDollars.isIn(String(text[..<match[0]!.startIndex].suffix(4))) { return nil }
                guard let low = Self.amount(match[1]!), let high = Self.amount(match[2]!) else { return nil }
                return 40_000 <= low && low <= high && high <= 1_000_000 ? Pay(low, high) : nil
            })
    }

    private static func amount(_ text: Substring) -> Int? {
        let text = text.replacing(",", with: "")
        guard text.lowercased().hasSuffix("k") else { return Int(text) }
        return Double(String(text.dropLast()).trimmed).map { Int($0 * 1000) }
    }
}

extension Workplace {
    private static let onsite = Pattern(#"on-?\s?site|in-?\s?office"#)

    /// What a text says about where the work is done.
    init?(in text: String?) {
        let text = text?.lowercased() ?? ""
        if text.contains("hybrid") {
            self = .hybrid
        } else if text.contains("remote") || text.contains("distributed") {
            self = .remote
        } else if Self.onsite.isIn(text) {
            self = .onsite
        } else {
            return nil
        }
    }
}
