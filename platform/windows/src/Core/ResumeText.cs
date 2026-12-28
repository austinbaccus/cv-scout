using UglyToad.PdfPig;
using UglyToad.PdfPig.DocumentLayoutAnalysis.TextExtractor;

namespace CVScout.Core;

/// <summary>What software gets out of a resume.</summary>
public static class ResumeText
{
    /// <summary>The text of a PDF, or null if it can't be read or doesn't have exactly one page.</summary>
    public static string? OfOnlyPage(byte[] pdf)
    {
        try
        {
            using var document = PdfDocument.Open(pdf);
            return document.NumberOfPages == 1 ? ContentOrderTextExtractor.GetText(document.GetPage(1)) : null;
        }
        // The reader has many errors of its own for a damaged file, with nothing in common.
        catch (Exception error) when (error is not OutOfMemoryException) { return null; }
    }
}
