import CVScoutCore
import Foundation

/// The experience document: the only source for what a resume may say.
///
/// Its layout is fixed by the headings it uses: "### Organization: Title (dates)" for jobs and education, and "**Name** (link)" for
/// projects. Names, titles, dates and contact details on a resume always come from here, never from an agent.
struct Experience: Sendable {
    /// The document isn't laid out as expected.
    struct Unreadable: Error, Equatable { let message: String }

    struct Entry: Sendable, Equatable {
        var name: String
        var title = ""
        var dates = ""
        var link = ""
        var text = ""

        var heading: String { name + (title.isEmpty ? "" : ": \(title)") + (dates.isEmpty ? "" : " (\(dates))") }
    }

    enum Kind: String, Sendable { case job, project }

    let contact: [String: String]
    let education: [Entry]
    let jobs: [Entry]
    let projects: [Entry]
    let skills: String
    /// Everything that may be used on a resume.
    let text: String

    private static let work = "Professional experience"
    private static let schools = "Education and university work"
    /// Background for interviews. The document says to keep it off resumes.
    private static let notForResumes = Pattern(#"^(Rules for using this document|How .+ works with AI|Open questions)$"#, exact: true)
    /// Entries under Education with one of these as their title go in the resume's Education section. The rest there are jobs, such as
    /// a teaching assistant.
    private static let degree = Pattern(
        #"^((A|B|M)\.? ?(A|S|Ed|Eng|F\.?A|B\.?A|S\.?N|S\.?W|P\.?H)\b|(Ph|Ed|Pharm)\.? ?D\b|(J|M)\.? ?D\b|GED\b"#
            + #"|(Associate|Bachelor|Master|Doctor)('s|s)?( of| in| degree|$)|(High school )?diploma|Certificate|Certification|Licen[sc]e)"#,
        exact: true)
    private static let contactRow = Pattern(#"^\| ([^|]+?) \| ([^|]+?) \|$"#, exact: true, byLine: true)
    private static let headingWithDates = Pattern(#"^(.*?)(?: \(([^()]*\d{4}[^()]*)\))?$"#, exact: true)
    /// A project's first line. An asterisk in a name is written as \*.
    private static let projectName = Pattern(#"^\*\*((?:\\\*|[^*\n])+)\*\*(?: \([^\n]*\))?\s*$"#, exact: true)
    private static let address = Pattern(#"https?://[^\s)]+"#, exact: true)

    init(_ markdown: String) throws {
        let parts = Self.parts(markdown.replacing("\r\n", with: "\n"), under: "##")
        let sections = Dictionary(parts.map { ($0.heading, $0.body) }) { $1 }
        func section(_ name: String) throws -> String {
            guard let section = sections[name] else { throw Unreadable(message: "The experience document has no \"\(name)\" section") }
            return section
        }

        var contact: [String: String] = [:]
        for row in Self.contactRow.matches(in: try section("Contact")) {
            let (key, value) = (String(row[1]!), String(row[2]!))
            // "sam@example.com (for all applications)" is an address with a note.
            contact[key] = key == "Phone" ? value : value.components(separatedBy: " (")[0]
        }
        let jobs = Self.parts(try section(Self.work), under: "###").map(Self.entry)
        let schooling = Self.parts(try section(Self.schools), under: "###").map(Self.entry)
        projects = Self.projects(try section("Projects"))
        skills = try section("Skills")
        for needed in ["Name", "Email", "Phone", "Location"] where contact[needed] == nil {
            throw Unreadable(message: "The experience document has no \"\(needed)\" under Contact")
        }
        self.contact = contact
        education = schooling.filter { Self.degree.isIn($0.title) }
        self.jobs = jobs + schooling.filter { !Self.degree.isIn($0.title) }
        text = parts.filter { !Self.notForResumes.isIn($0.heading) }.map(\.body).joined(separator: "\n")
    }

    /// The entry with this name. Its full heading works too.
    func entry(_ kind: Kind, called name: String) -> Entry? {
        let wanted = Self.plain(name).lowercased()
        return (kind == .job ? jobs : projects).first {
            [$0.name, "\($0.name): \($0.title)", $0.heading].contains { $0.lowercased() == wanted }
        }
    }

    // MARK: - Reading Markdown

    private static let link = Pattern(#"\[([^\]]+)\]\([^)]+\)"#, exact: true)
    private static let listMark = Pattern(#"^\s*(?:[-*]|\d+\.)\s+"#, exact: true, byLine: true)
    private static let marks = Pattern(#"\*\*|`|\\(?=[*_])"#, exact: true)

    /// Text without Markdown marks, on one line.
    static func plain(_ markdown: String) -> String {
        var text = markdown
        // From the last one, so that the places of the others stay right.
        for match in link.matches(in: markdown).reversed() { text.replaceSubrange(match[0]!.startIndex..<match[0]!.endIndex, with: match[1]!) }
        text = marks.replaced(in: listMark.replaced(in: text, with: ""), with: "")
        for (curly, straight) in [("’", "'"), ("“", "\""), ("”", "\"")] { text = text.replacing(curly, with: straight) }
        return text.singleSpaced
    }

    /// The parts of a text under each heading of one level.
    private static func parts(_ text: String, under mark: String) -> [(heading: String, body: String)] {
        var parts: [(heading: String, lines: [Substring])] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("\(mark) "), line.count > mark.count + 1 {
                parts.append((String(line.dropFirst(mark.count + 1)), []))
            } else if !parts.isEmpty {
                parts[parts.count - 1].lines.append(line)
            }
        }
        return parts.map { ($0.heading.trimmed, $0.lines.joined(separator: "\n")) }
    }

    private static func entry(_ part: (heading: String, body: String)) -> Entry {
        let match = headingWithDates.first(in: plain(part.heading))
        let halves = String(match?[1] ?? "").split(separator: ": ", maxSplits: 1, omittingEmptySubsequences: false)
        return Entry(
            name: String(halves.first ?? ""), title: halves.count > 1 ? String(halves[1]) : "", dates: String(match?[2] ?? ""), text: part.body)
    }

    private static func projects(_ body: String) -> [Entry] {
        var projects: [Entry] = []
        var isInside = false
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if let name = projectName.first(in: String(line))?[1] {
                let link = address.first(in: String(line))?[0]
                projects.append(Entry(name: plain(String(name)), link: String(link ?? "")))
                isInside = true
            } else if line.hasPrefix("### ") {
                isInside = false
            } else if isInside {
                projects[projects.count - 1].text += "\(line)\n"
            }
        }
        return projects
    }
}
