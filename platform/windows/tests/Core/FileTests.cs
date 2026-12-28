using System.IO.Compression;
using System.Text;
using System.Text.Json.Nodes;
using static CVScout.Tests.Installation;

namespace CVScout.Tests.Core;

public sealed class FileTests : IDisposable
{
    private readonly Installation app = new(isSetUp: false);
    private Store Store => app.Store;
    private static readonly string portable = Expect.CaseFile("portable.cvscout");

    public void Dispose() => app.Dispose();

    /// <summary>The same file with one entry changed. null takes the entry out.</summary>
    private string Changed(string file, string name, Func<string, string?> change)
    {
        var copy = Path.Combine(app.Folder, $"{Guid.NewGuid():N}.cvscout");
        File.Copy(file, copy);
        using var archive = ZipFile.Open(copy, ZipArchiveMode.Update);
        var entry = archive.GetEntry(name)!;
        string text;
        using (var reader = new StreamReader(entry.Open())) text = reader.ReadToEnd();
        entry.Delete();
        if (change(text) is not { } changed) return copy;
        using var writer = new StreamWriter(archive.CreateEntry(name).Open());
        writer.Write(changed);
        return copy;
    }

    private static Func<string, string?> About(Action<JsonObject> change) => text =>
    {
        var about = JsonNode.Parse(text)!.AsObject();
        change(about);
        return about.ToJsonString();
    };

    // Everything

    [Theory]
    [InlineData("portable.cvscout")]
    [InlineData("mac.cvscout")]
    [InlineData("windows.cvscout")]
    public void AFileFromAnotherVersionBringsEverythingOver(string name)
    {
        var file = Expect.CaseFile(name);
        var inside = Store.LookInside(file);
        Assert.Equal((4, 1, 1, 1), (inside.Jobs, inside.Applications, inside.Sources, inside.Resumes));
        Store.ImportEverything(file);

        var job = Store.Job(app.Id(1));
        Assert.Equal("Tab\there\nand \\backslash\\ and 日本", job.Description);
        Assert.Equal((100_000, Workplace.Remote, true), (job.PayMin, job.Workplace, job.Preferred));
        Assert.Equal("2026-12-01 10:20:30.123456+00", PostgresText.Write(job.PostedAt!.Value));
        Assert.Equal((4, Decider.Agent, 1, Decider.User, "Acme"), (job.Fit, job.FitBy, job.Rank, job.DecidedBy, job.SourceName));
        // An approval doesn't travel.
        var draft = Store.Draft(job.Id);
        Assert.Equal(JobProgress.ToApprove, job.Progress);
        Assert.Null(draft.ApprovedAt);
        Assert.Equal(["Yes", "None"], draft.Answers.Select(answer => answer.Answer));
        Assert.Equal(AnswerSource.User, draft.Answers[1].Source);
        Assert.Equal("%PDF-1.7 example", File.ReadAllText(Store.ResumeFile(draft.Resume!)));
        Assert.Contains(@"A\n\""B\""", Store.ResumeFor(job.Id)!.Content);
        var application = Assert.Single(Store.Applications());
        Assert.Equal((Stage.PhoneScreen, "Called"), (application.Stage, application.Notes));
        Assert.Equal([Stage.Applied, Stage.PhoneScreen], application.Events.Select(step => step.Stage));
        var profile = Store.Profile();
        Assert.Equal(["Nurse", @"Käse, ""quoted"" \ slash"], profile.JobTitles);
        Assert.Equal(["Reno, NV"], profile.PreferredPlaces);
        Assert.Equal("Line one\nLine\ttwo \\N", profile.Notes);
        Assert.Equal([Workplace.Remote, Workplace.Hybrid], profile.Workplaces);
        Assert.Equal(["space"], profile.Industries);
        Assert.Equal(["Corrected", "First version"], Store.DocumentVersions(PersonalDocument.Experience).Select(version => version.Note));
        Assert.Equal(["None"], Store.SavedAnswers().Select(answer => answer.Answer));
        Assert.Equal(2, Store.CandidateTotals().Known);
        Assert.Equal("Down", Store.Sources()[0].LastError);
        // Saved jobs are recognized, and new ones get numbers that aren't taken.
        var twin = new Posting("https://other.com/x", "Software Engineer 2") { Company = "ACME, Inc.", Location = "Seattle, WA" };
        Assert.Equal(1, Store.SavePostings([twin]).Duplicates);
        Assert.True(Store.AddJob("https://x.com/77", "New", "X").Id > 4);
    }

    [Fact]
    public void EverythingSurvivesGoingOutAndIn()
    {
        Store.ImportEverything(portable);
        Store.Database.Write(db => db.Run(
            """
            INSERT INTO resume_screenings (resume_id, verdict, reasons, changes, requirements, overruled_at, created_at)
              SELECT id, 'improve', '["No \"Go\", or {any}"]', '["Show it"]', '[{"requirement":"Go","required":true,"shown":"no"}]', 5, 4 FROM resumes
            """));
        Store.Database.Write(db => db.Run("UPDATE drafts SET state = 'needs_user', blocker = 'A login', blocker_kind = 'other'"));
        var before = app.Contents();
        Assert.Contains("resume_screenings: ", before);
        var file = Path.Combine(app.Folder, "out.cvscout");
        Store.ExportEverything(file);
        // The other versions' tests import this one.
        if (Environment.GetEnvironmentVariable("UPDATE_CASES") is not null) File.Copy(file, Expect.CaseFile("windows.cvscout"), overwrite: true);
        using var other = new Installation();
        other.Store.ImportEverything(file);
        Assert.Equal(before, other.Contents());
        Assert.Equal(Store.ResumeFiles().Select(resume => resume.Name), other.Store.ResumeFiles().Select(resume => resume.Name));
        Assert.Single(Directory.EnumerateFileSystemEntries(other.Store.Folders.Resumes));
    }

    [Fact]
    public void AFileFromBeforeTheNewNameStillWorks()
    {
        var file = Changed(portable, "about.json", About(about =>
        {
            about["format"] = "career-blops-data";
            about["migrations"]!.AsArray().RemoveAt(12);
        }));
        file = Changed(file, "tables/jobs", text => text.Replace("\tuser\t", "\tsomebody\t"));
        file = Changed(file, "tables/drafts", text => text.Replace("\"user\"", "\"somebody\""));
        Store.ImportEverything(file);
        Assert.Equal(Decider.User, Store.Job(app.Id(1)).DecidedBy);
        Assert.Equal(AnswerSource.User, Store.Draft(app.Id(1)).Answers[^1].Source);
    }

    [Fact]
    public void ABlockerFromAnOlderFileGetsItsKind()
    {
        Store.ImportEverything(Changed(portable, "tables/drafts", text => text.Replace("\\N\tapproved", "Asks for an account\tneeds_user")));
        Assert.Equal(Attention.AccountNeeded, Store.Draft(app.Id(1)).BlockerKind);
    }

    [Fact]
    public void ABadFileChangesNothing()
    {
        Store.ImportEverything(portable);
        var resume = Store.ResumeFile(Store.ResumeFiles()[0].Name);
        File.WriteAllText(resume, "%PDF newer");
        var before = app.Contents();
        foreach (var (name, change, problem) in new (string, Func<string, string?>, string)[]
        {
            ("about.json", About(about => about["format"] = "other"), "isn't a file"), ("about.json", _ => null, "isn't a file"),
            ("about.json", About(about => about["version"] = 2), "newer version"),
            ("about.json", About(about => about["migrations"] = new JsonArray("9999_later.sql")), "newer version"),
            ("about.json", About(about => about["migrations"] = new JsonArray("0002_separate_finder.sql")), "damaged"),
            ("about.json", About(about => about["tables"] = new JsonObject()), "damaged"), ("tables/jobs", _ => null, "damaged"),
            ("tables/jobs", text => text[..40], "damaged"), ("tables/jobs", _ => "", "damaged"), ("tables/profile", _ => "", "damaged"),
            ("tables/candidate_searches", _ => "soon\n", "damaged"),
        })
        {
            var file = Changed(portable, name, change);
            Expect.Refused(problem, () => Store.ImportEverything(file));
            Assert.Equal(before, app.Contents());
        }
        Assert.Equal("%PDF newer", File.ReadAllText(resume));
        Assert.Single(Directory.EnumerateFileSystemEntries(Store.Folders.Resumes));
        var hello = Path.Combine(app.Folder, "hello");
        File.WriteAllText(hello, "hello");
        Expect.Refused("isn't a file", () => Store.ImportEverything(hello));
        Expect.Refused("isn't a file", () => Store.LookInside(hello));
    }

    [Theory]
    [InlineData("resumes/../../evil.pdf")]
    [InlineData(@"resumes/..\..\evil.pdf")]
    [InlineData("resumes//evil.pdf")]
    [InlineData("resumes/C:/evil.pdf")]
    public void AResumeCannotBeWrittenElsewhere(string name)
    {
        var file = Changed(portable, "about.json", text => text);
        using (var archive = ZipFile.Open(file, ZipArchiveMode.Update)) archive.CreateEntry(name);
        Expect.Refused("isn't allowed", () => Store.ImportEverything(file));
        Assert.Empty(Directory.EnumerateFiles(app.Folder, "*evil*", SearchOption.AllDirectories));
        Assert.False(File.Exists(Path.Combine(app.Folder, "..", "evil.pdf")));
        Assert.Equal(0, Store.Jobs(new(JobList.All)).Total);
    }

    [Fact]
    public void WorkFromBeforeAnImportIsRefused()
    {
        Store.ImportEverything(portable);
        var (source, old) = (Store.Sources()[0].Id, Store.DataId);
        Store.ImportEverything(portable);
        Expect.Refused("Other data", () => Store.SavePostings([], source, complete: true, from: old));
        Expect.Refused("Other data", () => Store.FinishCheck(source, from: old));
        Store.SavePostings([], source, complete: true, from: Store.DataId);
    }

    [Fact]
    public void ANewInstallationCanBeExportedToo()
    {
        var file = Path.Combine(app.Folder, "out.cvscout");
        Store.ExportEverything(file);
        Store.ImportEverything(file);
        Assert.Equal(3, Store.MissingDocuments().Count);
    }

    [Fact]
    public void DataFromANewerVersionIsNotOpened()
    {
        Store.Database.Write(db => db.Run("PRAGMA user_version = 999"));
        Expect.Refused("newer version", () => new Store(Store.Folders));
    }

    [Theory]
    [InlineData("2026-12-25 04:52:00.5+05:30", "2026-12-24 23:22:00.500000+00")]
    [InlineData("2026-12-25T04:52:00Z", "2026-12-25 04:52:00+00")]
    [InlineData("1969-12-31 23:59:59.999999+00", "1969-12-31 23:59:59.999999+00")]
    [InlineData("2024-02-29 00:00:00-08", "2024-02-29 08:00:00+00")]
    [InlineData("tomorrow", null)]
    [InlineData("2026-13-25 04:52:00Z", null)]
    public void TimesFromEverywhere(string text, string? same)
    {
        var time = PostgresText.Time(text);
        Assert.Equal(same, time is null ? null : PostgresText.Write(DateTimeOffset.FromMicros(time.Value.Micros)));
    }

    // The profile

    private static ProfileFile ProfileFile(Action<JsonObject>? change = null)
    {
        var file = JsonNode.Parse(File.ReadAllText(Expect.CaseFile("portable-profile.json")))!.AsObject();
        change?.Invoke(file);
        return CVScout.Core.ProfileFile.Read(Encoding.UTF8.GetBytes(file.ToJsonString()));
    }

    [Fact]
    public void AProfileMovesToANewInstallation()
    {
        for (var i = 0; i < 2; i++) Store.ImportProfile(ProfileFile(file => file["format"] = "career-blops-profile"));
        Assert.Contains("25 patients", Store.Document(PersonalDocument.Experience));
        Assert.Single(Store.DocumentVersions(PersonalDocument.Experience));
        Assert.Equal(["Nurse", @"Käse, ""quoted"" \ slash"], Store.Profile().JobTitles);
        // An agent has to see which company an answer was for, although that job isn't here.
        Assert.Equal(["Acme"], Store.SavedAnswers().Select(answer => answer.Company));

        using var other = new Installation(isSetUp: false);
        other.Store.ImportProfile(CVScout.Core.ProfileFile.Read(Store.ExportProfile()));
        Assert.Equal(Store.SavedAnswers(), other.Store.SavedAnswers());
        Assert.Equal(Store.Profile(), other.Store.Profile());
    }

    [Fact]
    public void AnExportedProfileLooksLikeThoseOfTheOtherVersions()
    {
        Store.ImportProfile(ProfileFile());
        static IEnumerable<string> Names(JsonNode? node, string path = "") => node switch
        {
            JsonObject parts => parts.SelectMany(part => Names(part.Value, $"{path}/{part.Key}")),
            JsonArray items when items.Any(item => item is JsonObject) => Names(items[0], $"{path}/0"),
            _ => [path],
        };
        Assert.Equal(Names(JsonNode.Parse(File.ReadAllText(Expect.CaseFile("portable-profile.json")))).Order(), Names(JsonNode.Parse(Store.ExportProfile())).Order());
    }

    [Fact]
    public void OnlyTheChosenPartsAreImported()
    {
        Store.ImportProfile(ProfileFile(), [ProfilePart.Experience]);
        Assert.Equal([PersonalDocument.ApplicationAnswers, PersonalDocument.RelevantJobs], Store.MissingDocuments());
        Assert.Empty(Store.SavedAnswers());
        Assert.Empty(Store.Profile().JobTitles);
    }

    [Fact]
    public void AnOlderFileKeepsTheSettingsItDoesNotHave()
    {
        Store.ChangeProfile(profile => profile with { Notes = "No nights" });
        Store.ImportProfile(ProfileFile(file => file["job_preferences"]!["settings"]!.AsObject().Remove("notes")));
        Assert.Equal("No nights", Store.Profile().Notes);
        Assert.Equal(["space"], Store.Profile().Industries);
    }

    [Fact]
    public void ABadProfileChangesNothing()
    {
        var before = app.Contents();
        static JsonObject Preferences(string document, JsonNode? payMin = null) =>
            new() { ["document"] = document, ["settings"] = payMin is null ? null : new JsonObject { ["pay_min"] = payMin } };
        foreach (var (change, problem) in new (Action<JsonObject>, string)[]
        {
            (file => file["format"] = "other", "isn't a profile"), (file => file["version"] = 2, "newer version"),
            (file => file.Remove("form_answers"), "form answers"), (file => file["experience"] = "# Me", "no \"## Contact\" section"),
            (file => file["experience"] = Experience + "\0x", "characters"), (file => file["experience"] = 5, "mistake in experience"),
            (file => file["job_preferences"] = Preferences("x", "lots"), "mistake in job_preferences → settings → pay_min"),
            (file => file["job_preferences"] = Preferences("x", 900_000), "highest pay"), (file => file["job_preferences"] = Preferences(" "), "empty"),
            (file => file["form_answers"] = new JsonObject { ["given"] = new JsonArray(new JsonObject()) }, "mistake in form_answers → given"),
        })
            Expect.Refused(problem, () => Store.ImportProfile(ProfileFile(change)));
        Assert.Equal(before, app.Contents());
    }

    // Clearing old files

    private void Close(long job, int daysAgo) => Store.Database.Write(db => db.Run(
        "UPDATE jobs SET closed_at = $at, description = 'Text' WHERE id = $id", ("at", DateTimeOffset.UtcNow.AddDays(-daysAgo)), ("id", job)));

    private string Resume(long job) => Store.ResumeFor(job)!.File!;
    private bool Exists(string file) => File.Exists(Path.Combine(Store.Folders.Resumes, file));

    [Fact]
    public void AReplacedResumeIsClearedAndTheNewestStays()
    {
        var job = app.Accepted();
        app.MakeResume(job);
        var old = Resume(job);
        // A new version that isn't finished doesn't replace anything yet.
        Store.SendBackResume(job, "Shorter");
        Assert.Equal(0, Store.StorageUse().OldResumes);
        app.MakeResume(job);
        Assert.Equal((1, Pdf.Length), (Store.StorageUse().OldResumes, Store.StorageUse().OldResumesBytes));
        Assert.Equal(1, Store.ClearOldFiles().Resumes);
        Assert.False(Exists(old));
        Assert.Equal([Resume(job)], Store.ResumeFiles().Select(file => file.Name));
        Assert.Equal(new(0, 0, 0), Store.ClearOldFiles());
    }

    [Fact]
    public void JobsThatAreOverLoseTheirFilesButStayKnown()
    {
        long[] jobs = [app.Accepted(1), app.Accepted(2), app.Accepted(3)];
        foreach (var job in jobs) app.MakeResume(job);
        string[] files = [.. jobs.Select(Resume)];
        Close(jobs[0], 31);
        Close(jobs[1], 29);
        var cleared = Store.ClearOldFiles();
        Assert.Equal((1, 1), (cleared.Resumes, cleared.Descriptions));
        Assert.Equal([false, true, true], files.Select(Exists));
        Assert.Null(Store.Job(jobs[0]).Description);
        Assert.Equal("Text", Store.Job(jobs[1]).Description);
        Assert.Single(Store.KnownUrls([Posting(1).Url]));
    }

    [Fact]
    public async Task WhatWasSentIsKept()
    {
        var sent = app.Accepted();
        app.MakeResume(sent);
        var file = Resume(sent);
        app.MakeResume(sent);
        Store.AddApplication(sent, file);
        Close(sent, 400);
        var unsure = await app.Approved(2);
        Store.StartSubmission(unsure);
        Close(unsure, 400);
        // A newer resume replaced the sent one, but the sent one is part of the application.
        Assert.Equal(new(0, 0, 0), Store.ClearOldFiles());
        Assert.True(Exists(file));
    }

    [Fact]
    public void OtherFilesInTheFolderAreLeftAlone()
    {
        var job = app.Accepted();
        app.MakeResume(job);
        File.WriteAllText(Path.Combine(Path.GetDirectoryName(Store.ResumeFile(Resume(job)))!, "notes.txt"), "Mine");
        Close(job, 31);
        Assert.Equal(1, Store.ClearOldFiles().Resumes);
        Assert.EndsWith("/notes.txt", Assert.Single(Store.ResumeFiles()).Name);
    }
}
