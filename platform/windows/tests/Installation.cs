using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace CVScout.Tests;

/// <summary>A new installation in a folder of its own, whose clock can be moved. The folder is deleted afterwards.</summary>
public sealed class Installation : TimeProvider, IDisposable
{
    public static readonly string Repository = Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>().First(data => data.Key == "Repository").Value!;

    public const string Experience = """
        # Sam Doe

        ## Contact

        | Field | Value |
        |---|---|
        | Name | Sam Doe |
        | Email | sam@example.com |
        | Phone | (555) 010-0000 |
        | Location | Reno, NV |

        ## Professional experience

        ### Acme: Nurse (2020 – 2024)

        - Cared for 20 patients a day.

        ## Education and university work

        ## Projects

        ## Skills

        """;

    public static readonly byte[] Pdf = "%PDF-1.7 test"u8.ToArray();
    public static readonly FormAnswer Answer = new("Are you a U.S. citizen?", "Yes", AnswerSource.ApplicationAnswers);
    public static readonly MissingAnswer Notice = new("Notice period?");

    private TimeSpan ahead;

    public string Folder { get; } = Path.Combine(Path.GetTempPath(), $"cv-scout-test-{Guid.NewGuid():N}");
    public Store Store { get; }

    public Installation(bool isSetUp = true, LinkChecker? links = null)
    {
        Store = new(new(Path.Combine(Folder, "data.sqlite"), Path.Combine(Folder, "resumes"), Repository), links ?? new(_ => Task.FromResult(404)), this);
        if (!isSetUp) return;
        Store.SaveDocument(PersonalDocument.Experience, Experience);
        Store.SaveDocument(PersonalDocument.ApplicationAnswers, "# Standard answers");
        Store.SaveDocument(PersonalDocument.RelevantJobs, "# What counts as a relevant job");
    }

    public void Dispose()
    {
        Store.Dispose();
        // On Windows a virus scanner can still be looking at a file that was just written.
        for (var tries = 1; Directory.Exists(Folder); tries++)
        {
            try { Directory.Delete(Folder, recursive: true); } catch (IOException) when (tries < 20) { Thread.Sleep(100); }
        }
    }

    public override DateTimeOffset GetUtcNow() => base.GetUtcNow() + ahead;

    public void Wait(TimeSpan time) => ahead += time;

    /// <summary>Everything in the database, for comparing.</summary>
    public string Contents() => Store.Database.Read(db =>
    {
        var tables = db.All("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite%' ORDER BY name", row => row.Text("name"));
        var contents = new StringBuilder();
        foreach (var table in tables)
        {
            using var rows = db.Command($"SELECT * FROM {table} ORDER BY 1").ExecuteReader();
            while (rows.Read()) contents.AppendLine($"{table}: {string.Join(" | ", Enumerable.Range(0, rows.FieldCount).Select(i => $"{rows.GetName(i)}={rows.GetValue(i)}"))}");
        }
        return contents.ToString();
    });

    // Shortcuts

    /// <summary>The numbers at the end of the addresses, in the order of a list.</summary>
    public int[] Queue(JobQuery query) => [.. Store.Jobs(query).Items.Select(job => int.Parse(job.Url.Split('/')[^1]))];
    public int[] Queue(JobList list = JobList.New) => Queue(new JobQuery(list));

    public long Accepted(int n = 1, string company = "Acme")
    {
        Store.SavePostings([Posting(n, company: company)]);
        return Store.Judge(Id(n), true, Decider.Agent, "Fits", 2).Id;
    }

    public long Id(int n) => Store.Database.Read(db => db.Number("SELECT id FROM jobs WHERE url LIKE $url", ("url", $"%/{n}")));

    public JobProgress? Progress(long job) => Store.Job(job).Progress;

    /// <summary>A finished resume. Without a verdict it is left unscreened.</summary>
    public void MakeResume(long job, Verdict? verdict = Verdict.Interview)
    {
        var resume = Store.SaveResume(job, """{"experience": []}""");
        Store.FinishResume(resume.Id, Pdf, 90);
        if (verdict is { } given && Progress(job) == JobProgress.ToScreen) Screen(job, given);
    }

    public Screening Screen(long job, Verdict verdict) =>
        Store.SaveScreening(job, Store.ResumeToScreen(job).Resume.Id, verdict, ["Because"], ["Show Go"], [new("Go", Shown.No)]);

    public Task<Draft> Prepare(long job, FormAnswer[]? answers = null, params MissingAnswer[] missing) =>
        Store.SaveDraft(job, "https://acme.com/apply", answers ?? [Answer], missing);

    public async Task<long> Approved(int n = 1)
    {
        var job = Accepted(n);
        MakeResume(job);
        Store.Approve([new(await Prepare(job))]);
        return job;
    }

    public long[] Needing(AgentStep step) => [.. Store.JobsNeeding(step).Items.Select(ready => ready.Job.Id)];

    public static Posting Posting(
        int n, string? title = null, string? company = "Acme", string? location = "Seattle, WA", Workplace? workplace = null, int? payMin = null,
        int? payMax = null, string? description = "Do it", DateTimeOffset? postedAt = null, bool preferred = false, int score = 1,
        string? rejection = null) =>
        new($"https://acme.com/jobs/{n}", title ?? $"Software Engineer {n + 1}")
        {
            Company = company, Location = location, Workplace = workplace, PayMin = payMin, PayMax = payMax, Description = description,
            PostedAt = postedAt, Preferred = preferred, Score = score, Rejection = rejection,
        };
}

internal static class Expect
{
    /// <summary>The work is refused, with a message that has these words.</summary>
    public static void Refused(string words, Action work) => Assert.Contains(words, Assert.Throws<Problem>(work).Message);

    public static async Task Refused(string words, Func<Task> work) => Assert.Contains(words, (await Assert.ThrowsAsync<Problem>(work)).Message);

    /// <summary>One of the files in shared/cases, which every version of CV Scout has to pass.</summary>
    public static T Cases<T>(string name)
    {
        var options = new JsonSerializerOptions(Json.Options) { RespectRequiredConstructorParameters = false };
        return JsonSerializer.Deserialize<T>(File.ReadAllText(CaseFile(name)), options)!;
    }

    public static string CaseFile(string name) => Path.Combine(Installation.Repository, "shared", "cases", name);
}
