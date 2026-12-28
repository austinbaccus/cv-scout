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
        return document.page(at: 0)?.string
        #else
        // PDFs are only made and read on a Mac. Elsewhere, tests hand in text in place of a PDF.
        return String(decoding: pdf, as: UTF8.self)
        #endif
    }
}
