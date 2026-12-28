import CVScoutCore
import Foundation

/// What an agent wrote for a resume.
struct Content: Decodable, Sendable {
    struct Line: Decodable, Sendable {
        var text: String
        /// The sentences in the experience document that back this line, word for word.
        var sources: [String]
    }
    struct Entry: Decodable, Sendable {
        var entry: String
        var bullets: [Line]
    }
    struct Skills: Decodable, Sendable {
        var group: String
        var items: [String]
    }
    var summary: Line?
    var experience: [Entry]?
    var projects: [Entry]?
    var skills: [Skills]
}

/// A resume ready for layout, with the document's own names and dates.
struct ResumePage: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        var name: String
        var title = ""
        var dates = ""
        var link = ""
        var bullets: [String] = []
        var gpa = ""
    }
    struct Skills: Sendable, Equatable {
        var group: String
        var items: String
    }
    var contact: [String: String]
    var summary = ""
    var experience: [Entry] = []
    var projects: [Entry] = []
    var skills: [Skills] = []
    var education: [Entry] = []
}

/// Checks that every line of a resume is backed by the experience document.
///
/// This catches what code can catch: a quote that isn't there, and numbers, names and claims of leading that the quote or entry doesn't
/// have. It can't tell whether a sentence is a fair summary, so the agent and the user still read the result.
struct Checks {
    let document: Experience
    private let skills: String
    private let skillNames: [String]

    init(_ document: Experience) {
        self.document = document
        skills = Experience.plain(document.skills)
        skillNames = Self.skillRow.matches(in: document.skills).flatMap { row in
            Self.between.replaced(in: Experience.plain(String(row[1]!)), with: "\n").split(separator: "\n").map(String.init)
        }.filter { $0.count > 3 && $0 != "Skills" }
    }

    private static let skillRow = Pattern(#"^\| [^|]+ \| ([^|]+) \|$"#, exact: true, byLine: true)
    private static let between = Pattern(#",\s*|\s*[()]\s*|\s+and\s+"#, exact: true)

    /// The resume, and everything wrong with it.
    func check(_ content: Content) -> (page: ResumePage, problems: [String]) {
        var problems: [String] = []
        var page = ResumePage(
            contact: document.contact,
            education: document.education.map { entry in
                var shown = Self.shown(entry)
                shown.gpa = Self.gpa.first(in: entry.text)?[1].map(String.init) ?? ""
                return shown
            })
        if let summary = content.summary {
            problems += check(summary, called: "The summary", scope: document.text)
            page.summary = summary.text.trimmed
        }
        page.experience = check(content.experience ?? [], .job, &problems)
        page.projects = check(content.projects ?? [], .project, &problems)
        for group in content.skills {
            let unknown = group.items.filter { !Self.has(skills, Experience.plain($0)) }
            if !unknown.isEmpty { problems.append("Skills: \(unknown.joined(separator: ", ")) isn't in the experience document's Skills table") }
            page.skills.append(.init(group: group.group, items: group.items.joined(separator: ", ")))
        }
        return (page, problems)
    }

    private static let gpa = Pattern(#"GPA (\d\.\d+)"#, exact: true)

    private static func shown(_ entry: Experience.Entry) -> ResumePage.Entry {
        .init(name: entry.name, title: entry.title, dates: entry.dates, link: entry.link)
    }

    private func check(_ items: [Content.Entry], _ kind: Experience.Kind, _ problems: inout [String]) -> [ResumePage.Entry] {
        var found: [(entry: Experience.Entry, item: Content.Entry)] = []
        for item in items {
            guard let entry = document.entry(kind, called: item.entry) else {
                let options = (kind == .job ? document.jobs : document.projects).map(\.name).joined(separator: "; ")
                problems.append("There is no \(kind.rawValue) called \"\(item.entry)\". There are: \(options)")
                continue
            }
            if found.contains(where: { $0.entry == entry }) {
                problems.append("\(entry.name) is listed twice")
            } else {
                found.append((entry, item))
            }
        }
        return found.map { entry, item in
            for (number, bullet) in item.bullets.enumerated() {
                problems += check(bullet, called: "\(entry.name), bullet \(number + 1)", scope: "\(entry.heading)\n\(entry.text)")
            }
            var shown = Self.shown(entry)
            shown.bullets = item.bullets.map(\.text.trimmed)
            return shown
        }
    }

    /// Whether the experience document has lines that aren't on this resume. Someone early in their career may have too few to fill a page.
    func hasMoreToTell(than content: Content) -> Bool {
        let used = Set(((content.experience ?? []) + (content.projects ?? [])).flatMap(\.bullets).flatMap(\.sources).map(Experience.plain))
        let lines = (document.jobs + document.projects).flatMap { Self.listItem.matches(in: $0.text).map { Experience.plain(String($0[0]!)) } }
        return lines.contains { line in !line.contains("[CONFIRM") && !used.contains { line.contains($0) || $0.contains(line) } }
    }

    private static let listItem = Pattern(#"^[-*] .+$"#, exact: true, byLine: true)

    // MARK: - One line

    /// What is wrong with one line. `scope` is the part of the document it may draw on.
    func check(_ line: Content.Line, called place: String, scope: String) -> [String] {
        let (text, scope) = (Experience.plain(line.text), Experience.plain(scope))
        guard !text.isEmpty else { return ["\(place) is empty"] }
        let quotes = line.sources.map(Experience.plain)
        if quotes.isEmpty { return ["\(place) has no source in the experience document"] }
        var problems: [String] = []
        for quote in quotes {
            if quote.count < 15 || !scope.lowercased().contains(quote.lowercased()) {
                problems.append("\(place): the source \"\(quote.prefix(80))\" isn't in this part of the experience document, word for word")
            } else if quote.contains("[CONFIRM") {
                problems.append("\(place): its source is waiting for the user to confirm it, so leave it off")
            }
        }
        if !problems.isEmpty { return problems }
        let backing = quotes.joined(separator: " ")
        for number in Self.numbers(text).subtracting(Self.numbers(backing)).sorted() {
            let written = number.formatted(.number.precision(.significantDigits(1...10)).locale(Locale(identifier: "en_US")))
            problems.append("\(place): the number \(written) isn't in its source")
        }
        let names = Self.names(text).union(skillNames.filter { Self.has(text, $0) })
        let unknown = names.filter { !Self.isKnown($0, in: scope) }.sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }
        if !unknown.isEmpty { problems.append("\(place): \(unknown.joined(separator: ", ")) isn't mentioned in this part of the experience document") }
        for match in Self.lowerWord.matches(in: text.lowercased()) {
            let word = String(match[0]!)
            if let claim = Self.claims[word], !claim.isIn(backing) { problems.append("\(place): its source doesn't say \"\(word)\"") }
        }
        return problems.unique
    }

    private static let lowerWord = Pattern("[a-z][a-z-]*", exact: true)
    /// Words that make a claim bigger. They need the same claim in the source.
    private static let claims = [
        "led": #"\bled\b|\blead\b"#, "lead": #"\bled\b|\blead\b"#, "leading": #"\bled\b|\blead\b"#, "sole": #"\bsole\b"#,
        "solely": #"\bsole\b"#, "single-handedly": #"\bsole\b"#, "managed": #"\bmanag"#, "mentored": #"\bmentor"#,
        "spearheaded": #"\bled\b|\blead\b"#, "headed": #"\bled\b|\blead\b"#, "directed": #"\bdirect"#, "expert": #"\bexpert"#,
        "award-winning": #"\baward"#, "first": #"\bfirst\b"#, "best": #"\bbest\b"#, "largest": #"\blargest\b"#, "most": #"\bmost\b"#,
        "only": #"\bonly\b"#, "all": #"\ball\b"#, "every": #"\bevery\b"#, "senior": #"\bsenior\b"#, "principal": #"\bprincipal\b"#,
    ].mapValues { Pattern($0) }

    private static let scales = ["k": 1e3, "thousand": 1e3, "m": 1e6, "million": 1e6, "b": 1e9, "billion": 1e9]
    private static let numberWords = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    private static let numberWord = Pattern(#"\b(\#(numberWords.joined(separator: "|")))\b"#)
    private static let number = Pattern(#"(?<![\w.])(\d[\d,]*(?:\.\d+)?)\s?(k|m|b|thousand|million|billion)?\b"#)
    /// Names with a digit in them, such as GPT-4o, K3s and YOLOv8n.
    private static let nameWithDigit = Pattern(#"\b[A-Za-z][A-Za-z.+#-]*\d(?:[\w.-]*\w)?"#, exact: true)
    /// Capitals inside a word, or a capital at its start.
    private static let name = Pattern(#"(?<![\w.])(?:[A-Z][\w+#]*|[a-z]+[A-Z][\w+#]*|\.NET)(?:[.-][A-Za-z][\w+#]*)*"#, exact: true)
    private static let sentenceEnd = Pattern(#"[.:;!?]\s+$"#, exact: true)
    private static let versioned = Pattern(#"-\d"#, exact: true)
    /// Two names for one thing.
    private static let aliases = ["kubernetes": "k3s", "k8s": "k3s", "postgres": "postgresql"]

    private static func numbers(_ text: String) -> Set<Double> {
        var text = nameWithDigit.replaced(in: text, with: " ")
        for match in numberWord.matches(in: text).reversed() {
            let word = match[0]!
            text.replaceSubrange(word.startIndex..<word.endIndex, with: String(numberWords.firstIndex(of: word.lowercased())! + 1))
        }
        return Set(
            number.matches(in: text).compactMap { match in
                let scale = match[2].flatMap { scales[$0.lowercased()] } ?? 1
                return Double(match[1]!.replacing(",", with: "")).map { ($0 * scale * 1e6).rounded() / 1e6 }
            })
    }

    private static func has(_ text: String, _ name: String) -> Bool {
        Pattern(#"(?<![\w+#])\#(Pattern.escaped(name))(?![\w+#])"#).isIn(text)
    }

    /// Words that look like the name of a product, technology or organization.
    private static func names(_ text: String) -> Set<String> {
        var found = Set(nameWithDigit.matches(in: text).map { String($0[0]!) })
        for match in name.matches(in: text) {
            let word = match[0]!
            let startsSentence = word.startIndex == text.startIndex || sentenceEnd.isIn(String(text[..<word.startIndex]))
            let rest = word.dropFirst()
            // "Built" at the start of a sentence isn't a name, but "FastAPI" and "AWS" are.
            let isOrdinary = rest.contains(where: \.isLowercase) && !rest.contains(where: \.isUppercase)
            if !(startsSentence && isOrdinary) { found.insert(String(word)) }
        }
        return found
    }

    private static func isKnown(_ name: String, in text: String) -> Bool {
        if has(text, name) || has(text, aliases[name.lowercased()] ?? name) { return true }
        // LLMs for LLM, and Python-based for Python.
        if (name.hasSuffix("s") && has(text, String(name.dropLast()))) || has(text, "\(name)s") { return true }
        // GPT-5 isn't covered by another GPT.
        if versioned.isIn(name) { return false }
        let parts = name.split(whereSeparator: { "-/".contains($0) }).map(String.init).filter { $0.first?.isUppercase == true }
        return !parts.isEmpty && parts != [name] && parts.allSatisfy { isKnown($0, in: text) }
    }
}
