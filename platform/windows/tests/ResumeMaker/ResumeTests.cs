using System.Text.Json;
using CVScout.ResumeMaker;
using UglyToad.PdfPig;
using Maker = CVScout.ResumeMaker.ResumeMaker;

namespace CVScout.Tests.ResumeMaker;

public class ResumeTests
{
    // The cases in shared/cases/resumes.json, which come from the portable version's resume maker.
    private sealed record CheckedCase(JsonElement Content, string[] Problems, bool MoreToTell);
    private sealed record EntryCase(string Name, string Title, string Dates, string Link, string[] Bullets, string? Gpa)
    {
        public ResumePage.Entry Entry => new(Name, Title, Dates, Link, Gpa ?? "") { Bullets = [.. Bullets] };
    }
    private sealed record ResumeCase(
        Dictionary<string, string> Contact, string Summary, EntryCase[] Experience, EntryCase[] Projects, ResumePage.SkillGroup[] Skills, EntryCase[] Education);

    /// <param name="Lines">The baseline of each line, and where it starts and ends.</param>
    private sealed record PageCase(string Name, ResumeCase Resume, int Fill, double[][] Lines)
    {
        public ResumePage Page => new(Resume.Contact)
        {
            Summary = Resume.Summary, Experience = [.. Resume.Experience.Select(entry => entry.Entry)], Projects = [.. Resume.Projects.Select(entry => entry.Entry)],
            Skills = [.. Resume.Skills], Education = [.. Resume.Education.Select(entry => entry.Entry)],
        };
    }
    private sealed record CaseFile(string Experience, CheckedCase[] Checked, PageCase[] Pages);

    private static readonly CaseFile cases = Expect.Cases<CaseFile>("resumes.json");
    private static readonly string fonts = Path.Combine(Installation.Repository, "shared", "fonts");
    private static readonly Typesetter typesetter = new(fonts);

    // What a resume may say

    [Fact]
    public void EveryLineNeedsBacking()
    {
        var checks = new Checks(new(cases.Experience));
        Assert.All(cases.Checked, item =>
        {
            var content = Content.Read(item.Content.GetRawText());
            Assert.Equal(item.Problems, checks.Check(content).Problems);
            Assert.Equal(item.MoreToTell, checks.HasMoreToTell(content));
        });
    }

    [Fact]
    public void ADocumentBacksItsOwnLines()
    {
        var document = new Experience(cases.Experience);
        var checks = new Checks(document);
        var lines = document.Jobs.Concat(document.Projects)
            .SelectMany(entry => entry.Text.Split('\n').Where(line => line.StartsWith("- ")).Select(line => (entry, line))).ToList();
        Assert.Equal(7, lines.Count);
        Assert.All(lines, item =>
        {
            var text = Experience.Plain(item.line);
            Assert.Equal(item.line.Contains("[CONFIRM"), checks.Check(new(text, [text]), "x", $"{item.entry.Heading}\n{item.entry.Text}").Any());
        });
    }

    private static Experience WithTitle(string title) => new(cases.Experience.Replace("B.S. Computer Science", title));

    [Theory, InlineData("B.S. Computer Science"), InlineData("BSN"), InlineData("MBA"), InlineData("Associate degree in Accounting"), InlineData("Bachelor of Arts")]
    [InlineData("High school diploma"), InlineData("Certificate in Welding"), InlineData("Ph.D. History")]
    public void AnyKindOfEducationCounts(string title) =>
        Assert.Equal((title, "2018 – 2022"), Assert.Single(WithTitle(title).Education.Select(school => (school.Title, school.Dates))));

    [Theory, InlineData("Teaching Assistant"), InlineData("Associate Editor"), InlineData("Master Scheduler")]
    public void AJobAtASchoolIsNotADegree(string title)
    {
        Assert.Empty(WithTitle(title).Education);
        Assert.Equal(["Acme", "Beta", "State University"], WithTitle(title).Jobs.Select(job => job.Name));
    }

    [Fact]
    public void TheDocumentIsReadWhole()
    {
        var document = new Experience(cases.Experience.Replace("\n", "\r\n"));
        Assert.Equal(("sam@example.com", "(555) 010-0000"), (document.Contact["Email"], document.Contact["Phone"]));
        Assert.Equal(["Chess *bot*", "Notes"], document.Projects.Select(project => project.Name));
        Assert.Equal("https://github.com/samdoe/chess", document.Projects[0].Link);
        Assert.Equal("- A notes app in React.", document.Projects[1].Text.Trim());
        Assert.DoesNotContain("Never invent", document.Text);
        Assert.DoesNotContain("Claude", document.Text);
        Assert.Throws<Unusable>(() => new Experience(cases.Experience.Replace("## Projects", "## Stuff")));
    }

    // How it looks

    [Fact]
    public void ItLooksLikeThePortableVersionsResume() => Assert.All(cases.Pages, item =>
    {
        var layout = new Layout(item.Page, typesetter);
        Assert.Equal(item.Fill, layout.Fill);
        var rows = layout.Texts.GroupBy(text => Math.Round(text.Baseline, 2)).OrderBy(row => row.Key).ToList();
        Assert.Equal(item.Lines.Length, rows.Count);
        foreach (var (row, line) in rows.Zip(item.Lines))
        {
            Assert.Equal(line[0], row.Key, tolerance: 0.05);
            Assert.Equal(line[1], row.Min(text => text.X), tolerance: 1.5);
            Assert.Equal(line[2], row.Max(text => text.X + typesetter.Width(text.Runs, text.Size)), tolerance: 3);
        }
        Assert.Null(Maker.UnreadablePart(ResumeText.OfOnlyPage(PdfFile.Write(layout, item.Page, typesetter))!, item.Page));
    });

    [Theory]
    [InlineData("one two-|three")]
    [InlineData("reads and/|or writes")]
    [InlineData("in the years 2021–|2024")]
    [InlineData("before 30 |-40 °C")]
    [InlineData("the end |10\u00a0km off")]
    [InlineData("mmmmmmmmm|mmmmmmmmm|mm")]
    public void LinesBreakBetweenWords(string text)
    {
        var lines = text.Split('|').Select(line => line.TrimEnd()).ToArray();
        // As wide as the widest line has to be, so no other word fits.
        var width = lines.Max(line => typesetter.Width([new(line)], 10)) + 0.1;
        var found = typesetter.Lines([new(text.Replace("|", ""))], 10, width);
        Assert.Equal(lines, found.Select(line => string.Concat(line.Select(run => run.Text))));
    }

    [Fact]
    public void ThePdfHasATitleAnAuthorAndLinks()
    {
        var page = cases.Pages[3].Page;
        var folder = Environment.GetEnvironmentVariable("PICTURES");
        if (folder is not null)
            foreach (var (i, item) in cases.Pages.Index())
                File.WriteAllBytes(Path.Combine(folder, $"resume-{i + 1}.pdf"), PdfFile.Write(new(item.Page, typesetter), item.Page, typesetter));
        var pdf = PdfFile.Write(new(page, typesetter), page, typesetter);
        Assert.InRange(pdf.Length, 10_000, 150_000);
        using var document = PdfDocument.Open(pdf);
        Assert.Equal((1, "Sam Doe Resume", "Sam Doe"), (document.NumberOfPages, document.Information.Title, document.Information.Author));
        Assert.Equal(
            ["https://github.com/samdoe", "https://github.com/samdoe/chess", "https://www.linkedin.com/in/samdoe/", "mailto:sam@example.com"],
            document.GetPage(1).GetHyperlinks().Select(link => link.Uri).Order(StringComparer.Ordinal));
    }

    [Fact]
    public void HiringSoftwareHasToGetEverythingInOrder()
    {
        var page = cases.Pages[0].Page;
        var bullets = page.Experience[0].Bullets;
        const string dates = "May 2022 – January 2025";
        var text = $"Sam Doe Reno, NV | (555) 010-0000 | sam@example.com Summary {page.Summary} Experience Acme, Software Engineer {dates}"
            + $"{string.Join('\n', bullets)} Projects Chess bot (github.com/samdoe/chess) {page.Projects[0].Bullets[0]} Skills Go, C# Kubernetes (K3s)";
        Assert.Equal("Education", Maker.UnreadablePart(text, page));
        text += " Education State University, B.S. Computer Science 2018 – 2022";
        Assert.Null(Maker.UnreadablePart(text, page));
        // The dates have to be next to the title. After the bullets, they could be taken for the next job's.
        var undated = text.Replace(dates, "");
        foreach (var wrong in new[] { undated, $"{undated} {dates}", undated.Replace("Projects", $"{dates} Projects") })
            Assert.Equal($"Acme Software Engineer {dates}", Maker.UnreadablePart(wrong, page));
        Assert.Equal(bullets[0], Maker.UnreadablePart(text.Replace("three", "\ufffd"), page));
    }

    // From what an agent wrote to a file

    private static async Task<(Resume Resume, string Text)> Make(string content, bool isPublic = true)
    {
        using var installation = new Installation(links: new(_ => Task.FromResult(isPublic ? 200 : 404)));
        installation.Store.SaveDocument(PersonalDocument.Experience, cases.Experience);
        var job = installation.Accepted();
        installation.Store.SaveResume(job, content);
        var maker = new Maker(installation.Store, fonts, _ => { });
        Assert.Equal(1, await maker.MakeWaiting());
        Assert.Equal(0, await maker.MakeWaiting());
        var resume = installation.Store.ResumeFor(job)!;
        return (resume, resume.File is { } file ? ResumeText.OfOnlyPage(File.ReadAllBytes(installation.Store.ResumeFile(file)))! : "");
    }

    [Fact]
    public async Task FinishedResumesAreDrawnAgainOnce()
    {
        using var installation = new Installation(links: new(_ => Task.FromResult(200)));
        var store = installation.Store;
        store.SaveDocument(PersonalDocument.Experience, cases.Experience);
        var job = installation.Accepted();
        store.SaveResume(job, Written(34));
        var maker = new Maker(store, fonts, _ => { });
        await maker.MakeWaiting();
        var resume = store.ResumeFor(job)!;
        var file = store.ResumeFile(resume.File!);
        store.SaveScreening(job, resume.Id, Verdict.Interview, ["Fits"]);
        var mark = Path.Combine(store.Folders.Resumes, ".dates-next-to-titles");
        // The same words with a space more at the end, so that a new drawing can be told from it.
        byte[] old = [.. File.ReadAllBytes(file), (byte)'\n'];
        async Task<bool> IsDrawnAgain()
        {
            File.WriteAllBytes(file, old);
            await maker.RedrawOnce();
            return !File.ReadAllBytes(file).SequenceEqual(old);
        }

        Assert.True(await IsDrawnAgain());
        Assert.Equal(resume, store.ResumeFor(job));
        Assert.Equal([job], store.JobsNeeding(AgentStep.Prepare).Items.Select(item => item.Job.Id));
        Assert.False(await IsDrawnAgain());
        // The user approved other words than these.
        File.Delete(mark);
        store.SaveDocument(PersonalDocument.Experience, cases.Experience.Replace("(555) 010-0000", "(555) 010-9999"));
        Assert.False(await IsDrawnAgain());
        // This job won't get an application.
        File.Delete(mark);
        store.SaveDocument(PersonalDocument.Experience, cases.Experience);
        store.Judge(job, false, Decider.User);
        Assert.False(await IsDrawnAgain());
    }

    private static string Written(int lines, string group = "Languages")
    {
        object Line(string text, string source) => new { text, sources = new[] { source } };
        object[] bullets =
        [
            Line("Led the move of 1.4 million accounts to PostgreSQL in three months.", "Led the move of 1.4M accounts to PostgreSQL in 3 months."),
            Line("Helped cut response time from 30 seconds to 3.", "Helped cut response time from 30 seconds to 3 with a Go service."),
        ];
        return JsonSerializer.Serialize(new
        {
            summary = Line("Engineer from the billing team at Acme.", "Worked on the billing team."),
            experience = new[] { new { entry = "Acme", bullets = Enumerable.Range(0, lines).Select(i => bullets[i % 2]) } },
            projects = new[] { new { entry = "Chess *bot*", bullets = new[] { Line("Plays chess with PyTorch.", "Plays chess with PyTorch.") } } },
            skills = new[] { new { group, items = new[] { "Go", "C#" } }, new { group = "Cloud", items = new[] { "Kubernetes (K3s)" } } },
        });
    }

    [Fact]
    public async Task AGoodResumeBecomesAFile()
    {
        var (resume, text) = await Make(Written(34, group: "#read(\"/etc/passwd\") *x* $y$"));
        Assert.Empty(resume.Problems);
        Assert.Equal(ResumeState.Ready, resume.State);
        Assert.InRange(resume.PageFill!.Value, 95, 100);
        foreach (var part in new[] { "Sam Doe", "sam@example.com", "May 2022 – January 2025", "GPA 3.5", "github.com/samdoe/chess", "#read(\"/etc/passwd\") *x* $y$" })
            Assert.Contains(part, text);
    }

    [Fact]
    public async Task APrivateProjectIsNamedWithoutItsLink()
    {
        var (_, text) = await Make(Written(34), isPublic: false);
        Assert.Contains("Chess", text);
        Assert.DoesNotContain("samdoe/chess", text);
    }

    [Fact]
    public async Task LettersThatTheFontDoesNotHaveAreSentBack()
    {
        var (resume, _) = await Make(Written(34).Replace("Engineer from the billing team", "東京 billing team"));
        Assert.Contains("can't be read back at \"東京", Assert.Single(resume.Problems));
    }

    [Fact]
    public async Task TooMuchAndTooLittleAreSentBack()
    {
        Assert.Contains("Shorten or drop about", (await Make(Written(80))).Resume.Problems[0]);
        var (brief, _) = await Make(Written(2));
        Assert.Equal(ResumeState.Failed, brief.State);
        // Adding as many lines as it says there is room for fills the page.
        var room = int.Parse(Assert.Single(brief.Problems).Split("about ")[1].Split(' ')[0]);
        Assert.Empty((await Make(Written(2 + room))).Resume.Problems);
    }

    [Theory]
    [InlineData("{}", "\"skills\" is missing in the resume")]
    [InlineData("""{"skills": [], "experience": [{"entry": "Acme", "bullets": [{"text": 5, "sources": []}]}]}""",
        "experience, number 1, bullets, number 1, text has the wrong kind of value")]
    public async Task WhatCannotBeReadIsExplained(string content, string problem) =>
        Assert.Equal([$"The resume isn't laid out as it should be: {problem}"], (await Make(content)).Resume.Problems);
}
