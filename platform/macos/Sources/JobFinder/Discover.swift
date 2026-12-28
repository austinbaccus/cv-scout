import CVScoutCore
import Foundation
import ZIPFoundation

/// Finds the boards of companies nobody added: from a list that comes with the app, and once a month from the web.
///
/// Common Crawl publishes an index of the pages it has visited, sorted by address. The part about one hiring system is small, and the
/// addresses in it name the companies.
struct Discover {
    private static let collections = "https://data.commoncrawl.org/cc-index/collections/"
    private static let collection = Pattern(#"CC-MAIN-\d{4}-\d{2}"#, exact: true)

    /// Where each system's addresses are in the index, and which part of one names the board.
    private static let places = [
        ("greenhouse", "io,greenhouse,boards)", #"boards\.greenhouse\.io/([\w-]+)"#),
        ("greenhouse", "io,greenhouse,job-boards)", #"job-boards\.greenhouse\.io/([\w-]+)"#),
        ("ashby", "com,ashbyhq,jobs)", #"jobs\.ashbyhq\.com/([\w.%-]+)"#),
        ("lever", "co,lever,jobs)", #"jobs\.lever\.co/([\w.%-]+)"#),
        ("smartrecruiters", "com,smartrecruiters,", #"(?:jobs|careers)\.smartrecruiters\.com/([\w-]+)"#),
        ("workday", "com,myworkdayjobs,", #"([\w-]+\.wd\d+)\.myworkdayjobs\.com/(?:[a-z]{2}-[a-z]{2}(?=/)/)?([\w-]+)"#),
    ].map { ($0.0, $0.1, Pattern(#""url": "https?://\#($0.2)"#)) }
    private static let notABoard = Pattern(#"^(embed|v1|robots|favicon|sitemap|wday|_next|api|static|assets|oneclick-ui|sr-jobs|[a-z]{2}|[a-z]{2}-[a-z]{2})$"#)
    private static let notForMost = Pattern(
        #"private|referral|confidential|internal|redeploy|agency|campus|early|student|intern|universit|co-?op|emea|apac"#)
    private static let sitesPerCompany = 2

    // MARK: - The list that comes with the app

    /// Reads a table with the columns feed, board, name and industry.
    static func boards(inTable text: String) -> [FoundBoard] {
        text.split(whereSeparator: \.isNewline).dropFirst().compactMap { line in
            let cells = cells(line)
            guard cells.count >= 2, !cells[0].isEmpty, !cells[1].isEmpty else { return nil }
            return FoundBoard(
                feed: cells[0], board: cells[1], name: cells.count > 2 ? cells[2].orNil : nil, industry: cells.count > 3 ? cells[3].orNil : nil)
        }
    }

    /// The cells of one row. A cell with a comma in it is in quotes, and a quote in it is written twice.
    private static func cells(_ line: Substring) -> [String] {
        var cells = [""]
        var isQuoted = false
        for character in line {
            if character == "\"" {
                isQuoted.toggle()
                // This one follows the end of a quote, so the two together mean one quote.
                if isQuoted, cells[cells.count - 1].isEmpty == false { cells[cells.count - 1].append("\"") }
            } else if character == ",", !isQuoted {
                cells.append("")
            } else {
                cells[cells.count - 1].append(character)
            }
        }
        return cells
    }

    // MARK: - The web

    private let web: Web
    private let base: String
    private let size: Int
    /// How much of the list of blocks is read at a time.
    private let step: Int

    /// Every board in the newest index.
    static func searchTheWeb(_ web: Web, step: Int = 400_000) async throws -> [FoundBoard] {
        let list = try await web.ask("\(collections)index.html", timeout: 60)
        if list.isError { throw SiteProblem.failed("Common Crawl answered with error \(list.status)") }
        guard let newest = collection.matches(in: String(decoding: list.body, as: UTF8.self)).compactMap({ $0[0].map(String.init) }).max() else {
            throw SiteProblem.failed("Common Crawl has no index")
        }
        let base = "\(collections)\(newest)/indexes/"
        let head = try await web.ask("\(base)cluster.idx", method: "HEAD", timeout: 30)
        guard !head.isError, let size = head.length else { throw SiteProblem.failed("Common Crawl's index can't be read") }
        let index = Discover(web: web, base: base, size: size, step: step)
        var found: [FoundBoard] = []
        for (feed, prefix, pattern) in places {
            found += try await index.boards(under: prefix, pattern).map { FoundBoard(feed: feed, board: $0) }
        }
        return found
    }

    private func boards(under prefix: String, _ pattern: Pattern) async throws -> [String] {
        // How often each board was seen, and where it was first.
        var seen: [[String]: (count: Int, place: Int)] = [:]
        for block in try await blocks(under: prefix) {
            let parts = block.split(separator: "\t")
            guard parts.count >= 4, let offset = Int(parts[2]), let length = Int(parts[3]) else { throw SiteProblem.failed("Common Crawl's index has changed") }
            let packed = try await part(of: String(parts[1]), offset..<(offset + length))
            for line in String(decoding: try Self.unpacked(packed), as: UTF8.self).split(separator: "\n") where line.hasPrefix(prefix) {
                guard let match = pattern.first(in: String(line)) else { continue }
                let name = match.dropFirst().compactMap { $0.map { $0.removingPercentEncoding ?? String($0) } }
                let place = seen.count
                seen[name, default: (0, place)].count += 1
            }
        }
        if seen.keys.first?.count == 2 { return Self.workdaySites(seen.map { ($0.key, $0.value.count, $0.value.place) }) }
        return seen.sorted { $0.value.place < $1.value.place }.map { $0.key[0] }.filter { !Self.notABoard.isIn($0) }
    }

    /// The busiest public sites of each company. The same site can appear in several spellings, and the most common one is kept.
    private static func workdaySites(_ seen: [(name: [String], count: Int, place: Int)]) -> [String] {
        struct Site { var name: String, count: Int }
        var hosts: [String] = []
        var sites: [String: [Site]] = [:]
        let busiestFirst = seen.sorted { ($1.count, $0.place) < ($0.count, $1.place) }
        for (name, count, _) in busiestFirst where !notABoard.isIn(name[1]) && !notForMost.isIn(name[1]) {
            let host = name[0].lowercased()
            if sites[host] == nil { hosts.append(host) }
            if let place = sites[host]?.firstIndex(where: { $0.name.lowercased() == name[1].lowercased() }) {
                sites[host]![place].count += count
            } else {
                sites[host, default: []].append(Site(name: name[1], count: count))
            }
        }
        return hosts.flatMap { host in
            sites[host]!.enumerated().sorted { ($1.element.count, $0.offset) < ($0.element.count, $1.offset) }.prefix(sitesPerCompany)
                .map { "\(host)/\($0.element.name)" }
        }
    }

    private func part(of file: String, _ range: Range<Int>) async throws -> Data {
        for attempt in 1...3 {
            do {
                let answer = try await web.ask(
                    base + file, headers: ["Range": "bytes=\(range.lowerBound)-\(range.upperBound - 1)"], timeout: 60)
                if answer.status == 206 { return answer.body }
                if !answer.isError { throw SiteProblem.failed("Common Crawl sent a whole file instead of a part") }
            } catch let problem as SiteProblem where problem != .offline && attempt < 3 {}
        }
        throw SiteProblem.failed("Common Crawl's index can't be read")
    }

    /// The index is split into blocks of 3,000 addresses. `cluster.idx` holds the first address of each block, in order. This gives its
    /// lines for the blocks that can have an address with this prefix.
    private func blocks(under prefix: String) async throws -> [String] {
        let prefix = Data(prefix.utf8)
        var position = try await start(of: prefix)
        var isMidway = position > 0
        var before: Data?
        var found: [Data] = []
        reading: while position < size {
            let data = try await part(of: "cluster.idx", position..<min(position + step, size))
            var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            let rest = lines.popLast() ?? Data()
            position += data.count - rest.count
            // The first line is probably cut off.
            if isMidway, !lines.isEmpty { lines.removeFirst() }
            isMidway = false
            for line in lines {
                if line.starts(with: prefix) {
                    // The first addresses can be at the end of the block before.
                    if let last = before { found.append(last) }
                    before = nil
                    found.append(line)
                } else if line.lexicographicallyPrecedes(prefix) {
                    before = line
                } else {
                    if let before { found.append(before) }
                    break reading
                }
            }
            if data.count == rest.count { break }
        }
        return found.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Somewhere shortly before the first block with this prefix.
    private func start(of prefix: Data) async throws -> Int {
        var (low, high) = (0, size)
        while high - low > 50_000 {
            let middle = (low + high) / 2
            let lines = try await part(of: "cluster.idx", middle..<min(middle + 4_001, size)).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            if lines.count > 2, lines[1].lexicographicallyPrecedes(prefix) { low = middle } else { high = middle }
        }
        return low
    }

    /// The content of a gzip file.
    static func unpacked(_ file: Data) throws -> Data {
        let bytes = [UInt8](file)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw SiteProblem.failed("Common Crawl sent something unexpected") }
        let flags = bytes[3]
        var start = 10
        if flags & 4 != 0 { start += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }
        for flag in [UInt8(8), 16] where flags & flag != 0 {
            // A name and a note, which both end with a zero.
            guard let end = bytes.indices.dropFirst(start).first(where: { bytes[$0] == 0 }) else { break }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        guard start < bytes.count - 8 else { throw SiteProblem.failed("Common Crawl sent something unexpected") }
        let packed = Data(bytes[start..<(bytes.count - 8)])
        var out = Data()
        _ = try Data.decompress(
            size: Int64(packed.count), bufferSize: 65_536, skipCRC32: true,
            provider: { position, count in
                let position = Int(position)
                return position < packed.count ? packed.subdata(in: position..<min(position + count, packed.count)) : Data()
            }, consumer: { out.append($0) })
        return out
    }
}
