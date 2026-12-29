import Foundation

#if canImport(PDFKit)
import PDFKit
#endif

/// What software gets out of a resume.
public enum ResumeText {
    /// The text of a PDF, or nil if it doesn't have exactly one page.
    public static func ofOnlyPage(_ pdf: Data) -> String? {
        #if canImport(PDFKit)
        guard let document = PDFDocument(data: pdf), document.pageCount == 1 else { return nil }
        return document.page(at: 0).map(text)
        #else
        // PDFs are only made and read on a Mac. Elsewhere, tests hand in text in place of a PDF.
        return String(decoding: pdf, as: UTF8.self)
        #endif
    }

    #if canImport(PDFKit)
    /// The text line by line, from the top of the page to its bottom.
    ///
    /// The page's own `string` takes what is on the right, such as a job's dates, for a column of its own. Then the dates come after the
    /// job's bullets, or after the title of the next job.
    private static func text(_ page: PDFPage) -> String {
        var lines: [(middle: Double, parts: [(left: Double, text: String)])] = []
        for part in page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine() ?? [] {
            let box = part.bounds(for: page)
            let found = (left: Double(box.minX), text: (part.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            // Bold and regular text on one line differ a little in height, and lines are at least 11 points apart.
            if let line = lines.firstIndex(where: { abs($0.middle - Double(box.midY)) < 3 }) { lines[line].parts.append(found) } else {
                lines.append((Double(box.midY), [found]))
            }
        }
        // A PDF counts from the bottom.
        return lines.sorted { $0.middle > $1.middle }
            .map { $0.parts.sorted { $0.left < $1.left }.map(\.text).joined(separator: " ") }.joined(separator: "\n")
    }
    #endif
}
