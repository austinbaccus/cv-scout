import Foundation

/// A piece of text in one style.
struct Run: Equatable, Sendable {
    var text: String
    var isBold = false
    var link: String?
    /// How much further apart its letters are.
    var spacing = 0.0
}

/// Measures text. On a Mac, Apple's CoreText does it.
protocol Typesetter {
    /// The width of runs next to each other.
    func width(_ runs: [Run], size: Double) -> Double
    /// The runs, split into lines that aren't wider than this.
    func lines(_ runs: [Run], size: Double, width: Double) -> [[Run]]
    /// The height of a capital, as a part of the font's size.
    func capHeight(bold: Bool) -> Double
}

/// Where everything goes on the page. Everything is in points, from the top left corner.
///
/// It's one column with standard headings, so that hiring software reads the text in the right order. The distances are the ones of the
/// portable version's template: a line reaches from the top of its capitals to its baseline, and the gaps come in between.
struct Layout: Equatable {
    struct Text: Equatable {
        var runs: [Run]
        var size: Double
        var x: Double
        var baseline: Double
    }

    static let width = 612.0
    static let height = 792.0
    static let side = 46.8
    static let top = 39.6
    static let bottom = height - top
    /// The whole page should be used. What is left below this is spread over the gaps between the sections.
    static let full = 95

    private(set) var texts: [Text] = []
    /// How far down each heading's line is.
    private(set) var rules: [Double] = []
    /// How much of the page it needs, in percent.
    var fill: Int { Int((100 * (end - Self.top) / (Self.bottom - Self.top)).rounded(.up)) }

    private static let size = 10.5
    private static let small = 9.5
    private static let leading = 0.55
    private static let headingUnit = 12.6

    private let typesetter: any Typesetter
    /// The baseline of the last line.
    private var end = Layout.top
    /// The gap that the last block asks for below it.
    private var below = 0.0
    /// The first of the texts and rules in each section that may move down.
    private var sections: [(text: Int, rule: Int)] = []

    static func == (one: Layout, other: Layout) -> Bool { one.texts == other.texts && one.rules == other.rules }

    init(_ page: ResumePage, _ typesetter: any Typesetter) {
        self.typesetter = typesetter
        addHeader(page.contact)
        if !page.summary.isEmpty {
            addHeading("Summary")
            add([Run(text: page.summary)], above: 0.6 * Self.size, below: 0.6 * Self.size)
        }
        startSection("Experience")
        page.experience.forEach { add($0) }
        if !page.projects.isEmpty {
            startSection("Projects")
            page.projects.forEach { add($0) }
        }
        startSection("Skills")
        for group in page.skills {
            let gap = Self.leading * Self.size
            add([Run(text: "\(group.group):", isBold: true), Run(text: " \(group.items)")], above: gap, below: gap)
        }
        if !page.education.isEmpty {
            startSection("Education")
            for entry in page.education {
                add(entry)
                if !entry.gpa.isEmpty { add([Run(text: "GPA \(entry.gpa)")], above: 0, below: 0.6 * Self.size) }
            }
        }
        // Only when it's full, so that a page with too little on it still looks that way.
        if (Self.full...100).contains(fill) { spread() }
    }

    /// Shares what is left of an almost full page between the sections.
    private mutating func spread() {
        let share = (Self.bottom - end) / Double(sections.count)
        for (number, section) in sections.enumerated() {
            let next = number + 1 < sections.count ? sections[number + 1] : (text: texts.count, rule: rules.count)
            for place in section.text..<next.text { texts[place].baseline += share * Double(number + 1) }
            for place in section.rule..<next.rule { rules[place] += share * Double(number + 1) }
        }
        // `fill` still says how much the text itself needs.
    }

    // MARK: - Blocks

    /// Moves down to the next baseline, for a line this high.
    private mutating func next(_ capital: Double, above: Double) { end += max(above, below) + capital }

    private func capital(_ runs: [Run], _ size: Double) -> Double {
        size * (runs.map { typesetter.capHeight(bold: $0.isBold) }.max() ?? 0)
    }

    private mutating func add(_ runs: [Run], x: Double = Layout.side, above: Double, below: Double) {
        for (number, line) in typesetter.lines(runs, size: Self.size, width: Self.width - Self.side - x).enumerated() {
            let gap = Self.leading * Self.size
            if number > 0 { self.below = gap }
            next(capital(line, Self.size), above: number == 0 ? above : gap)
            texts.append(Text(runs: line, size: Self.size, x: x, baseline: end))
        }
        self.below = below
    }

    private mutating func addCentered(_ runs: [Run], size: Double, above: Double) {
        next(capital(runs, size), above: above)
        texts.append(Text(runs: runs, size: size, x: (Self.width - typesetter.width(runs, size: size)) / 2, baseline: end))
        below = 0
    }

    private mutating func addHeader(_ contact: [String: String]) {
        addCentered([Run(text: contact["Name"] ?? "", isBold: true)], size: 20, above: 0)
        let between = Run(text: "  |  ")
        let email = contact["Email"] ?? ""
        let first = [Run(text: contact["Location"] ?? ""), between, Run(text: contact["Phone"] ?? ""), between, Run(text: email, link: "mailto:\(email)")]
        addCentered(first, size: Self.small, above: 20 * 0.75 / 1.4)
        let links = ["GitHub", "LinkedIn"].compactMap { contact[$0] }.map { [Run(text: Self.short($0), link: $0)] }
        if !links.isEmpty { addCentered(Array(links.joined(separator: [between])), size: Self.small, above: Self.leading * Self.small) }
    }

    private mutating func startSection(_ title: String) {
        sections.append((texts.count, rules.count))
        addHeading(title)
    }

    private mutating func addHeading(_ title: String) {
        let runs = [Run(text: title, isBold: true)]
        next(capital(runs, 11.5), above: Self.headingUnit)
        texts.append(Text(runs: runs, size: 11.5, x: Self.side, baseline: end))
        end += 3
        rules.append(end)
        below = 0.6 * Self.headingUnit
    }

    private mutating func add(_ entry: ResumePage.Entry) {
        var runs = [Run(text: entry.name, isBold: true)]
        if !entry.title.isEmpty { runs.append(Run(text: ", \(entry.title)")) }
        if !entry.link.isEmpty { runs += [Run(text: " ("), Run(text: Self.short(entry.link), link: entry.link), Run(text: ")")] }
        add(runs, above: 0.85 * Self.size, below: 0.5 * Self.size)
        if !entry.dates.isEmpty {
            let dates = [Run(text: entry.dates)]
            let x = Self.width - Self.side - typesetter.width(dates, size: Self.size)
            let last = texts[texts.count - 1]
            if last.x + typesetter.width(last.runs, size: Self.size) + Self.size > x {
                below = Self.leading * Self.size
                next(capital(dates, Self.size), above: 0)
                texts.append(Text(runs: dates, size: Self.size, x: x, baseline: end))
            } else {
                // The capitals of the bold font are a little lower.
                end += max(0, capital(dates, Self.size) - capital(last.runs, Self.size))
                texts[texts.count - 1].baseline = end
                texts[texts.count - 1].runs.append(space(after: last, until: x))
                texts[texts.count - 1].runs += dates
            }
            below = 0.5 * Self.size
        }
        for (number, bullet) in entry.bullets.enumerated() {
            let mark = [Run(text: "•")]
            let x = Self.side + 0.4 * Self.size
            let place = texts.count
            add([Run(text: bullet)], x: x + typesetter.width(mark, size: Self.size) + 0.5 * Self.size, above: number == 0 ? 0 : 0.55 * Self.size, below: 0.55 * Self.size)
            texts.insert(Text(runs: mark, size: Self.size, x: x, baseline: texts[place].baseline), at: place)
        }
        if !entry.bullets.isEmpty { below = 0.6 * Self.size }
    }

    /// Spaces between a title and its dates, which are one line of text with them. Software that reads a page by where things are would
    /// otherwise take the dates on the right for a column of their own, and give them after the bullets or the next job.
    private func space(after title: Text, until x: Double) -> Run {
        let gap = x - title.x - typesetter.width(title.runs, size: title.size)
        let width = typesetter.width([Run(text: " ")], size: title.size)
        let count = max(1, (gap / width).rounded(.down))
        return Run(text: String(repeating: " ", count: Int(count)), spacing: gap / count - width)
    }

    static func short(_ address: String) -> String {
        var short = address[...]
        for start in ["https://", "http://", "www."] where short.hasPrefix(start) { short = short.dropFirst(start.count) }
        while short.hasSuffix("/") { short = short.dropLast() }
        return String(short)
    }
}
