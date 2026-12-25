import Foundation

/// What a posting looks like when a step hands it over.
public struct Posting: Sendable, Equatable {
    public var url: String
    public var title: String
    public var company: String?
    public var location: String?
    public var workplace: Workplace?
    public var payMin: Int?
    public var payMax: Int?
    public var description: String?
    public var applyUrl: String?
    public var postedAt: Date?
    /// Remote, or in a place the user prefers. These jobs come first in the queue.
    public var preferred: Bool
    /// From 0 (probably not for the user) to 10, judged from the title. Better ones come first in the queue.
    public var score: Int
    /// Why this is a clear mismatch. nil sends the job to review.
    public var rejection: String?

    public init(
        url: String, title: String, company: String? = nil, location: String? = nil, workplace: Workplace? = nil, payMin: Int? = nil,
        payMax: Int? = nil, description: String? = nil, applyUrl: String? = nil, postedAt: Date? = nil, preferred: Bool = false,
        score: Int = 1, rejection: String? = nil
    ) {
        self.url = url
        self.title = title
        self.company = company
        self.location = location
        self.workplace = workplace
        self.payMin = payMin
        self.payMax = payMax
        self.description = description
        self.applyUrl = applyUrl
        self.postedAt = postedAt
        self.preferred = preferred
        self.score = score
        self.rejection = rejection
    }
}

/// How web addresses and job titles are kept, so that the same posting always compares equal.
///
/// These give the same results as the portable version's, letter for letter: a job that came from there has to be recognized here.
public enum WebAddress {
    private static let tracking: Set<String> = [
        "gh_src", "ref", "refid", "src", "source", "trk", "trackingid", "lever-source", "lever-origin", "fbclid", "gclid",
    ]
    /// Sites that host job boards for many companies, where the company is the first part of the path.
    private static let hostedBoards = ["greenhouse.io", "lever.co", "ashbyhq.com", "workable.com", "smartrecruiters.com"]
    /// Sites that list jobs from many companies.
    private static let jobBoards = [
        "builtin.com", "dice.com", "glassdoor.com", "hiring.cafe", "himalayas.app", "indeed.com", "joinhandshake.com",
        "linkedin.com", "monster.com", "remoteok.com", "remotive.com", "simplyhired.com", "usajobs.gov", "wellfound.com",
        "welcometothejungle.com", "weworkremotely.com", "workatastartup.com", "ziprecruiter.com",
    ]

    /// The parts of an address, taken apart without judging or changing them.
    struct Parts {
        var scheme = ""
        var authority = ""
        var path = ""
        var query = ""
        var fragment = ""

        init(_ url: String) {
            var rest = Substring(url)
            if let colon = rest.firstIndex(of: ":"), Self.isScheme(rest[..<colon]) {
                scheme = rest[..<colon].lowercased()
                rest = rest[rest.index(after: colon)...]
            }
            if rest.hasPrefix("//") {
                rest = rest.dropFirst(2)
                let end = rest.firstIndex { "/?#".contains($0) } ?? rest.endIndex
                authority = String(rest[..<end])
                rest = rest[end...]
            }
            if let hash = rest.firstIndex(of: "#") {
                fragment = String(rest[rest.index(after: hash)...])
                rest = rest[..<hash]
            }
            if let mark = rest.firstIndex(of: "?") {
                query = String(rest[rest.index(after: mark)...])
                rest = rest[..<mark]
            }
            path = String(rest)
        }

        /// The name of the server, without a user or port.
        var host: String {
            var name = authority[...]
            if let at = name.lastIndex(of: "@") { name = name[name.index(after: at)...] }
            if name.hasPrefix("["), let end = name.firstIndex(of: "]") { return name[name.index(after: name.startIndex)..<end].lowercased() }
            return (name.firstIndex(of: ":").map { name[..<$0] } ?? name).lowercased()
        }

        static func isScheme(_ text: Substring) -> Bool {
            guard let first = text.unicodeScalars.first, first.isASCIILetter else { return false }
            return text.unicodeScalars.allSatisfy { $0.isASCIILetter || $0.isASCIIDigit || "+-.".unicodeScalars.contains($0) }
        }
    }

    /// A web address in one canonical form.
    public static func clean(_ raw: String) throws -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        url.unicodeScalars.removeAll { "\t\r\n".unicodeScalars.contains($0) }
        if !startsWithScheme(url) || startsWithPort(url) { url = "https://\(url)" }
        let parts = Parts(url)
        guard ["http", "https"].contains(parts.scheme), parts.host.contains(".") else { throw Problem.invalid("Not a web address: \(url)") }
        if let at = parts.authority.lastIndex(of: "@"), parts.authority[..<at].contains(where: { $0 != ":" }) {
            throw Problem.invalid("A web address can't contain a user name or password")
        }
        let query = parts.query.split(separator: "&").compactMap { pair -> String? in
            let halves = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = decoded(halves[0])
            return isTracking(name) ? nil : "\(encoded(name))=\(encoded(halves.count > 1 ? decoded(halves[1]) : ""))"
        }.joined(separator: "&")
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        // Some sites route on the fragment ("#/job/123"), so only plain anchors are dropped.
        let fragment = parts.fragment.contains("/") ? "#\(parts.fragment)" : ""
        return "\(parts.scheme)://\(parts.authority.lowercased())\(path)\(query.isEmpty ? "" : "?\(query)")\(fragment)"
    }

    private static func startsWithScheme(_ url: String) -> Bool {
        url.firstIndex(of: ":").map { Parts.isScheme(url[..<$0]) } ?? false
    }

    /// "localhost:8080" looks like a scheme, but isn't one.
    private static func startsWithPort(_ url: String) -> Bool {
        let host = url.prefix { $0 != "/" }
        guard let colon = host.lastIndex(of: ":"), colon != host.startIndex else { return false }
        let port = host[host.index(after: colon)...]
        return !port.isEmpty && port.unicodeScalars.allSatisfy(\.isASCIIDigit)
    }

    private static func isTracking(_ name: String) -> Bool {
        let name = name.lowercased()
        return tracking.contains(name) || (name.hasPrefix("utm_") && name.count > 4 && name.dropFirst(4).unicodeScalars.allSatisfy(\.isWord))
    }

    private static func decoded(_ text: Substring) -> String {
        var bytes: [UInt8] = []
        var rest = Array(text.utf8)[...]
        while let byte = rest.popFirst() {
            if byte == UInt8(ascii: "%"), rest.count >= 2, let value = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) {
                bytes.append(value)
                rest = rest.dropFirst(2)
            } else {
                bytes.append(byte == UInt8(ascii: "+") ? UInt8(ascii: " ") : byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func encoded(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            let scalar = Unicode.Scalar(byte)
            if scalar.isASCIILetter || scalar.isASCIIDigit || "_.-~".unicodeScalars.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else if byte == UInt8(ascii: " ") {
                out += "+"
            } else {
                out += (byte < 16 ? "%0" : "%") + String(byte, radix: 16, uppercase: true)
            }
        }
        return out
    }

    /// A company's name, guessed from the address of its job site.
    public static func name(from url: String) -> String {
        let parts = Parts(url)
        let path = parts.path.split(separator: "/")
        var word: String
        if let first = path.first, hostedBoards.contains(where: { parts.host.hasSuffix(".\($0)") }) {
            word = String(first)
        } else {
            word = parts.host.split(separator: ".", omittingEmptySubsequences: false)
                .first { !["www", "jobs", "careers", "apply"].contains($0) }.map(String.init) ?? url
        }
        // Several marks in a row become one space.
        word = word.reduce(into: "") { name, character in
            let isMark = "-_%.".contains(character)
            if !(isMark && name.last == " ") { name.append(isMark ? " " : character) }
        }
        return word.contains(where: \.isUppercase) ? word : titleCased(word)
    }

    /// Every letter that follows something else than a letter becomes a capital.
    private static func titleCased(_ text: String) -> String {
        var out = ""
        var inWord = false
        for character in text {
            out += inWord ? character.lowercased() : character.uppercased()
            inWord = character.isLetter
        }
        return out
    }

    /// A best guess at whether a site is one company's or a job board. The user can change it.
    public static func kind(of url: String) -> SourceKind {
        let host = Parts(url).host
        // careers.linkedin.com is where LinkedIn itself hires.
        if host.hasPrefix("careers.") { return .company }
        return jobBoards.contains { ".\(host)".hasSuffix(".\($0)") } ? .board : .company
    }
}

enum Fingerprint {
    private static let companyForms: Set<String> = ["inc", "llc", "ltd", "corp", "corporation", "co", "company", "gmbh", "plc"]

    /// The same for one job at two addresses.
    static func of(company: String, title: String, location: String?) -> String {
        [withoutForm(company), title, location ?? ""].map(words).joined(separator: "|")
    }

    /// "Acme, Inc." is "Acme".
    private static func withoutForm(_ company: String) -> String {
        let name = company.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = name.lastIndex(where: \.isWhitespace) else { return name }
        var form = name[name.index(after: space)...].lowercased()
        if form.hasSuffix(".") { form.removeLast() }
        guard companyForms.contains(form) else { return name }
        var rest = name[..<space]
        while rest.last?.isWhitespace == true { rest.removeLast() }
        if rest.last == "," || rest.last == "." { rest.removeLast() }
        return String(rest)
    }

    private static func words(_ text: String) -> String {
        joinWords(text.lowercased()) { $0.isWord || $0 == "+" || $0 == "#" }
    }
}

/// The text with everything else than words left out, and one space between them.
func joinWords(_ text: String, keeping isKept: (Unicode.Scalar) -> Bool) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { isKept($0) ? $0 : " " }))
        .split(separator: " ").joined(separator: " ")
}

extension Unicode.Scalar {
    var isASCIILetter: Bool { ("a"..."z").contains(self) || ("A"..."Z").contains(self) }
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }

    /// A letter, a digit or an underscore, in any language.
    var isWord: Bool {
        if isASCII { return isASCIILetter || isASCIIDigit || self == "_" }
        return switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber:
            true
        default: false
        }
    }
}

extension String {
    package var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// nil when there is nothing but space.
    package var orNil: String? { trimmed.isEmpty ? nil : trimmed }

    /// Several spaces or line breaks become one space.
    package var singleSpaced: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
