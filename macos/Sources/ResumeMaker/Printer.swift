import CVScoutCore
import Foundation

#if canImport(CoreText)
import CoreGraphics
import CoreText
import PDFKit

extension ResumeMaker {
    /// `fonts` is the folder with the resume's font.
    public convenience init(store: Store, fonts: URL, report: @escaping @Sendable (String) -> Void = { _ in }) throws {
        let printer = try Printer(fonts: fonts)
        self.init(store: store, typesetter: printer, printer: { try printer.pdf($0, $1) }, report: report)
    }

    /// The text of a PDF as other software reads it, or nil if it doesn't have exactly one page.
    static func textOfOnlyPage(_ pdf: Data) throws -> String? {
        guard let document = PDFDocument(data: pdf), document.pageCount == 1 else { return nil }
        return document.page(at: 0)?.string
    }
}

/// Measures and draws with Apple's text and PDF frameworks.
struct Printer: Typesetter, @unchecked Sendable {
    // Fonts never change, so any thread may use them.
    private let regular: CGFont
    private let bold: CGFont

    init(fonts: URL) throws {
        func font(_ name: String) throws -> CGFont {
            guard let data = CGDataProvider(url: fonts.appending(path: "\(name).otf") as CFURL), let font = CGFont(data) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return font
        }
        regular = try font("LibertinusSerif-Regular")
        bold = try font("LibertinusSerif-Bold")
    }

    func capHeight(bold isBold: Bool) -> Double {
        let font = isBold ? bold : regular
        return Double(font.capHeight) / Double(font.unitsPerEm)
    }

    private func attributed(_ runs: [Run], _ size: Double) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for run in runs {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithGraphicsFont(run.isBold ? bold : regular, size, nil, nil),
                // Some software can't read letters that are drawn as one, such as "fi".
                NSAttributedString.Key(kCTLigatureAttributeName as String): 0,
            ]
            text.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return text
    }

    func width(_ runs: [Run], size: Double) -> Double {
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed(runs, size)), nil, nil, nil)
    }

    func lines(_ runs: [Run], size: Double, width: Double) -> [[Run]] {
        let text = attributed(runs, size)
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var lines: [[Run]] = []
        var start = 0
        while start < text.length {
            let length = max(1, CTTypesetterSuggestLineBreak(typesetter, start, width))
            lines.append(Self.runs(runs, from: start, length: length))
            start += length
        }
        return lines
    }

    /// A part of the runs, without the space at its end.
    private static func runs(_ runs: [Run], from start: Int, length: Int) -> [Run] {
        var found: [Run] = []
        var position = 0
        for run in runs {
            let text = run.text as NSString
            let range = NSIntersectionRange(NSRange(location: position, length: text.length), NSRange(location: start, length: length))
            if range.length > 0 {
                var part = run
                part.text = text.substring(with: NSRange(location: range.location - position, length: range.length))
                found.append(part)
            }
            position += text.length
        }
        while let last = found.last {
            var text = last.text
            while text.last?.isWhitespace == true { text.removeLast() }
            if text.isEmpty { found.removeLast() } else { found[found.count - 1].text = text; break }
        }
        return found
    }

    func pdf(_ layout: Layout, _ page: ResumePage) throws -> Data {
        let data = NSMutableData()
        let name = page.contact["Name"] ?? ""
        let details = [kCGPDFContextTitle: "\(name) Resume", kCGPDFContextAuthor: name] as CFDictionary
        var box = CGRect(x: 0, y: 0, width: Layout.width, height: Layout.height)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, details) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.beginPDFPage(nil)
        context.setLineWidth(0.5)
        // A PDF counts from the bottom.
        for rule in layout.rules {
            context.move(to: CGPoint(x: Layout.side, y: Layout.height - rule))
            context.addLine(to: CGPoint(x: Layout.width - Layout.side, y: Layout.height - rule))
            context.strokePath()
        }
        for text in layout.texts {
            let line = CTLineCreateWithAttributedString(attributed(text.runs, text.size))
            let baseline = Layout.height - text.baseline
            context.textPosition = CGPoint(x: text.x, y: baseline)
            CTLineDraw(line, context)
            var position = 0
            for run in text.runs {
                let end = position + run.text.utf16.count
                if let link = run.link.flatMap(URL.init(string:)) {
                    let (left, right) = (CTLineGetOffsetForStringIndex(line, position, nil), CTLineGetOffsetForStringIndex(line, end, nil))
                    context.setURL(
                        link as CFURL,
                        for: CGRect(x: text.x + left, y: baseline - 0.25 * text.size, width: right - left, height: text.size))
                }
                position = end
            }
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
#else
extension ResumeMaker {
    /// PDFs are only made and read on a Mac. Elsewhere, tests hand in text in place of a PDF.
    static func textOfOnlyPage(_ pdf: Data) throws -> String? { String(decoding: pdf, as: UTF8.self) }
}
#endif
