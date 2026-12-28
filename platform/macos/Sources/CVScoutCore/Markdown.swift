import Foundation

/// The parts of a document that agents wrote in Markdown, to show below each other. The text in them can still have bold words, links
/// and code.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(Int, String)
    case paragraph(String)
    /// The marker is "•", or a number such as "2.".
    case item(marker: String, depth: Int, String)
    case quote(String)
    case table(header: [String], rows: [[String]])
    case code(String)
    case line

    private static let heading = Pattern(#"^ {0,3}(#{1,6})\s+(.*?)\s*#*\s*$"#)
    private static let item = Pattern(#"^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$"#)
    private static let ruler = Pattern(#"^ {0,3}([-*_])(\s*\1){2,}\s*$"#)
    private static let underHeader = Pattern(#"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#)
    /// Notes for agents, which aren't part of the text.
    private static let comment = Pattern(#"<!--[\s\S]*?-->"#)

    public static func blocks(_ text: String) -> [MarkdownBlock] {
        let lines = comment.replaced(in: text, with: "").replacing("\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        // Lines that follow each other are one paragraph, or belong to the same item.
        var goesOn = false
        // How far each level of the current list is indented.
        var indents: [Int] = []
        var i = 0
        while i < lines.count {
            let line = lines[i], trimmed = line.trimmed
            i += 1
            if trimmed.isEmpty {
                goesOn = false
            } else if trimmed.hasPrefix("```") {
                let end = lines[i...].firstIndex { $0.trimmed.hasPrefix("```") } ?? lines.count
                blocks.append(.code(lines[i..<end].joined(separator: "\n")))
                (i, goesOn, indents) = (min(end + 1, lines.count), false, [])
            } else if let found = heading.first(in: line) {
                blocks.append(.heading(found[1]!.count, String(found[2]!)))
                (goesOn, indents) = (false, [])
            } else if ruler.isIn(line) {
                blocks.append(.line)
                (goesOn, indents) = (false, [])
            } else if let found = item.first(in: line) {
                let indent = found[1]!.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                while let last = indents.last, last >= indent { indents.removeLast() }
                indents.append(indent)
                let isNumber = found[2]!.first!.isNumber
                blocks.append(.item(marker: isNumber ? String(found[2]!) : "•", depth: indents.count - 1, String(found[3]!)))
                goesOn = true
            } else if line.contains("|"), i < lines.count, lines[i].contains("-"), underHeader.isIn(lines[i]), cells(lines[i]).count == cells(line).count {
                let header = cells(line)
                let end = lines[i...].dropFirst().firstIndex { !$0.contains("|") } ?? lines.count
                let rows = lines[(i + 1)..<end].map { row in
                    let cells = cells(row)
                    return header.indices.map { $0 < cells.count ? cells[$0] : "" }
                }
                blocks.append(.table(header: header, rows: rows))
                (i, goesOn, indents) = (end, false, [])
            } else if trimmed.hasPrefix(">") {
                let text = String(trimmed.dropFirst()).trimmed
                if goesOn, case .quote(let before) = blocks.last {
                    blocks[blocks.count - 1] = .quote(before + " " + text)
                } else {
                    blocks.append(.quote(text))
                }
                goesOn = true
            } else {
                switch blocks.last {
                case .paragraph(let before) where goesOn: blocks[blocks.count - 1] = .paragraph(before + " " + trimmed)
                case .item(let marker, let depth, let before) where goesOn:
                    blocks[blocks.count - 1] = .item(marker: marker, depth: depth, before + " " + trimmed)
                default:
                    blocks.append(.paragraph(trimmed))
                    if line.first != " " { indents = [] }
                }
                goesOn = true
            }
        }
        return blocks
    }

    /// The cells of a row such as "| a | b |". A "\|" is part of a cell.
    private static func cells(_ row: String) -> [String] {
        var row = Substring(row.trimmed.replacing("\\|", with: "\u{0}"))
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") { row.removeLast() }
        return row.split(separator: "|", omittingEmptySubsequences: false).map { String($0).replacing("\u{0}", with: "|").trimmed }
    }
}
