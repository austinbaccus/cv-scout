using System.Text.RegularExpressions;
using UglyToad.PdfPig;
using UglyToad.PdfPig.DocumentLayoutAnalysis.TextExtractor;

namespace CVScout.Core;

/// <summary>What software gets out of a resume.</summary>
public static class ResumeText
{
    private static readonly Regex spaces = new("[ \u00a0]{2,}", RegexOptions.CultureInvariant);

    /// <summary>The text of a PDF, or null if it can't be read or doesn't have exactly one page.</summary>
    public static string? OfOnlyPage(byte[] pdf)
    {
        try
        {
            using var document = PdfDocument.Open(pdf);
            // Resumes have a row of spaces between a title and its dates, and only one says anything.
            return document.NumberOfPages == 1 ? spaces.Replace(ContentOrderTextExtractor.GetText(document.GetPage(1)), " ") : null;
        }
        // The reader has many errors of its own for a damaged file, with nothing in common.
        catch (Exception error) when (error is not OutOfMemoryException) { return null; }
    }
}
