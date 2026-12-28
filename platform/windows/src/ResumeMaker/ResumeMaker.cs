using System.Text;
using System.Text.RegularExpressions;
using UglyToad.PdfPig;
using UglyToad.PdfPig.DocumentLayoutAnalysis.TextExtractor;

namespace CVScout.ResumeMaker;

/// <summary>
/// The resume maker: the code half of step 2.
///
/// An agent picks and words the lines of a resume and hands them in. This checks every line against the experience document, makes a
/// one-page PDF, and hands back the PDF or a list of what to fix. It keeps nothing of its own, so it can stop at any time.
/// </summary>
/// <param name="fonts">The folder with the resume's fonts.</param>
/// <param name="report">What it did, for the log. Never what a resume says.</param>
public sealed class ResumeMaker(Store store, string fonts, Action<string> report)
{
    private static readonly TimeSpan pause = TimeSpan.FromSeconds(2);

    /// <summary>Percent of the page that one line of text takes.</summary>
    private const double Line = 1.8;

    private readonly Typesetter typesetter = new(fonts);

    /// <summary>Works until it's told to stop.</summary>
    public async Task Run(CancellationToken stop)
    {
        var isWell = true;
        while (!stop.IsCancellationRequested)
        {
            try
            {
                await MakeWaiting(stop).ConfigureAwait(false);
                isWell = true;
            }
            catch (Exception error)
            {
                if (isWell && !stop.IsCancellationRequested) report($"The resume maker has to wait: {error.GetType().Name}");
                isWell = false;
            }
            try { await Task.Delay(pause, stop).ConfigureAwait(false); } catch (OperationCanceledException) { }
        }
    }

    /// <summary>Makes every resume that's waiting. Returns how many there were.</summary>
    internal async Task<int> MakeWaiting(CancellationToken stop = default)
    {
        var work = store.ResumesToMake();
        if (work.Items.Count == 0) return 0;
        var experience = store.Document(PersonalDocument.Experience);
        foreach (var resume in work.Items)
        {
            var (pdf, fill, problems) = await Make(resume.Content, experience).ConfigureAwait(false);
            stop.ThrowIfCancellationRequested();
            try
            {
                if (pdf is not null) store.FinishResume(resume.Id, pdf, fill, work.DataId);
                else store.FailResume(resume.Id, problems, work.DataId);
            }
            catch (Problem)
            {
                // It was replaced, or other data was imported, while it was being made.
            }
        }
        report($"The resume maker finished {work.Items.Count} {(work.Items.Count == 1 ? "resume" : "resumes")}");
        return work.Items.Count;
    }

    /// <summary>A PDF, or the problems to fix first.</summary>
    private async Task<(byte[]? Pdf, int? Fill, List<string> Problems)> Make(string written, string experience)
    {
        try
        {
            var content = Content.Read(written);
            var checks = new Checks(new(experience));
            var (page, problems) = checks.Check(content);
            var projects = new List<ResumePage.Entry>();
            // An employer couldn't open a private project, so it's named without its link.
            foreach (var project in page.Projects)
                projects.Add(project.Link == "" || await store.IsPublic(project.Link).ConfigureAwait(false) ? project : project with { Link = "" });
            page = page with { Projects = projects.ToItems() };
            var layout = new Layout(page, typesetter);
            var pdf = PdfFile.Write(layout, page, typesetter);
            if (SizeProblem(layout.Fill, checks.HasMoreToTell(content)) is { } problem) problems.Add(problem);
            if (layout.Fill <= 100 && UnreadablePart(TextOf(pdf), page) is { } part)
                problems.Add($"The PDF's text can't be read back at \"{part[..Math.Min(60, part.Length)]}\". Try plainer characters there");
            return problems.Count == 0 ? (pdf, layout.Fill, []) : (null, null, problems);
        }
        catch (Unusable problem)
        {
            return (null, null, [problem.Message]);
        }
        catch (Exception error)
        {
            report($"A resume couldn't be made: {error.GetType().Name}");
            return (null, null, ["The resume maker failed on this one. CV Scout's log has the details"]);
        }
    }

    private static string? SizeProblem(int fill, bool hasMoreToTell)
    {
        if (fill > 100)
            return $"It needs {fill}% of a page. Shorten or drop about {Math.Ceiling((fill - 100) / Line)} of the least relevant lines until it fits on one";
        return fill >= Layout.Full || !hasMoreToTell ? null
            : $"It fills only {fill}% of the page, and has to fill {Layout.Full}% or more. There is room for about {(int)((100 - fill) / Line)} more lines of"
                + " text. Add the most impressive things from the experience document that aren't on it yet";
    }

    // Reading it back

    /// <summary>The text of a PDF as other software reads it.</summary>
    internal static string TextOf(byte[] pdf)
    {
        using var document = PdfDocument.Open(pdf);
        return ContentOrderTextExtractor.GetText(document.GetPage(1));
    }

    /// <summary>The first part that hiring software wouldn't get out of the PDF, or not in its place.</summary>
    internal static string? UnreadablePart(string text, ResumePage page)
    {
        List<string> expected = [page.Contact["Name"], page.Contact["Phone"], page.Contact["Email"], page.Summary];
        foreach (var (title, entries) in new[] { ("Experience", page.Experience), ("Projects", page.Projects) })
        {
            if (entries.Count == 0) continue;
            expected.Add(title);
            foreach (var entry in entries) expected.AddRange([entry.Name, entry.Title, .. entry.Bullets]);
        }
        expected.AddRange(["Skills", .. page.Skills.Select(group => group.Items)]);
        if (page.Education.Count > 0) expected.AddRange(["Education", page.Education[0].Name]);
        // Line breaks and spacing differ between readers, so compare letters and digits only.
        var all = Letters(text);
        // Some readers take the dates on the right for a column of their own and give them last.
        if (page.Experience.Concat(page.Projects).Select(entry => entry.Dates).FirstOrDefault(dates => !all.Contains(Letters(dates), StringComparison.Ordinal)) is { } missing)
            return missing;
        var place = 0;
        foreach (var part in expected)
        {
            var wanted = Letters(part);
            var found = all.IndexOf(wanted, place, StringComparison.Ordinal);
            if (found < 0) return part;
            place = found + wanted.Length;
        }
        return null;
    }

    private static readonly Regex notALetter = Pattern.Exact(@"[\W_]+");

    private static string Letters(string text) => notALetter.Replace(text.Normalize(NormalizationForm.FormC).ToLowerInvariant(), "");
}
