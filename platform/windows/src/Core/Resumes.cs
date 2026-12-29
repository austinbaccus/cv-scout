using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace CVScout.Core;

/// <summary>A file in the resumes folder. Its name has "/" between folders, as in the database.</summary>
public sealed record ResumeFile(string Name, long Size, DateTimeOffset ModifiedAt);

public sealed partial class Store
{
    /// <summary>The jobs that are ready for a step, in the order to do them.</summary>
    public (int Total, Items<ReadyJob> Items) JobsNeeding(AgentStep step, int limit = 25)
    {
        var ready = step switch
        {
            AgentStep.Rate => $"j.fit = 0 AND a.id IS NULL AND (j.status = 'accepted' OR (j.status = 'new' AND {JobSql.InTurn}))",
            AgentStep.Resume => JobSql.NeedsResume,
            AgentStep.Screen => $"{JobSql.Progress} = 'to_screen'",
            AgentStep.Prepare => $"{JobSql.Progress} = 'resume_ready'",
            _ => $"{JobSql.Progress} = 'approved'",
        };
        var whole = $"{JobSql.From} WHERE ({ready}) AND j.closed_at IS NULL";
        return Database.Read(db => ((int)db.Number($"SELECT count(*) {whole}", Moments), db.All(
            $"""
            SELECT {JobSql.Columns}, r.problems AS resume_problems, r.feedback AS resume_feedback,
              (SELECT count(*) FROM jobs o LEFT JOIN applications oa ON oa.job_id = o.id LEFT JOIN drafts od ON od.job_id = o.id
                WHERE o.id <> j.id AND o.company_key = j.company_key AND (oa.applied_at > $month
                  OR (oa.id IS NULL AND od.job_id IS NOT NULL AND o.status = 'accepted' AND o.closed_at IS NULL)))
                AS others_at_company
            {whole} ORDER BY {JobSql.WorkOrder} LIMIT $limit
            """,
            row => new ReadyJob(
                Core.Job.From(row), row.List<string>("resume_problems"), row.TextOrNull("resume_feedback"), row.Number("others_at_company"),
                step == AgentStep.Resume ? LastRejection(db, row.Id("id")) : null),
            [.. Moments, ("limit", Math.Clamp(limit, 1, 100))])));
    }

    /// <summary>A job that can still be worked on.</summary>
    private Job OpenJob(Db db, long id)
    {
        var job = Job(db, id);
        if (job.ApplicationId is not null) throw new Problem("The user already applied to this job");
        if (job.Status == JobStatus.Rejected) throw new Problem("This job was turned down. The user can press Interested to bring it back");
        if (job.ClosedAt is not null) throw new Problem("This posting was taken down");
        if (job.Progress is JobProgress.Sending or JobProgress.CheckSent)
            throw new Problem("This application is being sent, or may have been. Leave it alone");
        return job;
    }

    /// <summary>Keep what the agent wrote, as a JSON object, for the resume maker to check and lay out.</summary>
    public Resume SaveResume(long job, string content)
    {
        if (!IsJsonObject(content)) throw new Problem("A resume has to be a JSON object");
        return Database.Write(db =>
        {
            OpenJob(db, job);
            if (ResumeFor(db, job) is { State: ResumeState.Ready } old && ScreeningOf(db, old.Id)?.OverruledAt is not null)
                throw new Problem("The user chose to use this job's resume as it is. If they want another one, they can ask for changes in CV Scout");
            // Feedback stays visible until a version is good enough to replace the one it was about.
            db.Run(
                """
                INSERT INTO resumes (job_id, content, created_at, feedback) VALUES ($job, $content, $now,
                  (SELECT feedback FROM resumes WHERE job_id = $job AND state <> 'ready' ORDER BY id DESC LIMIT 1))
                """, ("job", job), ("content", content), ("now", Now));
            var id = db.LastId;
            // Work has started, so it isn't waiting for a decision any more. Nobody decided on it, so decided_by stays empty.
            db.Run("UPDATE jobs SET status = 'accepted' WHERE id = $job AND status = 'new'", ("job", job));
            ResumeChanged(db, job);
            return Resume(db, id);
        });
    }

    private static bool IsJsonObject(string text)
    {
        try { return JsonNode.Parse(text) is JsonObject; } catch (JsonException) { return false; }
    }

    /// <summary>An approval covers one resume, so it ends when the resume changes.</summary>
    private void ResumeChanged(Db db, long job) => db.Run(
        """
        UPDATE drafts SET version = version + 1, updated_at = $now, approved_at = NULL,
          state = CASE WHEN state = 'approved' THEN 'ready' ELSE state END
         WHERE job_id = $job AND state IN ('needs_user', 'ready', 'approved')
        """, ("now", Now), ("job", job));

    private static Resume ReadResume(Row row) => new(
        row.Id("id"), row.Id("job_id"), row.Text("content"), row.Choice<ResumeState>("state"), row.List<string>("problems"),
        row.TextOrNull("file"), row.NumberOrNull("page_fill"), row.TextOrNull("feedback"), row.Time("created_at"));

    private static Resume Resume(Db db, long id) =>
        db.First("SELECT * FROM resumes WHERE id = $id", ReadResume, ("id", id)) ?? throw new Problem("No such resume");

    public Resume Resume(long id) => Database.Read(db => Resume(db, id));

    /// <summary>The newest version, whatever state it's in.</summary>
    public Resume? ResumeFor(long job) => Database.Read(db =>
    {
        Job(db, job);
        return ResumeFor(db, job);
    });

    public Resume? ResumeFor(Db db, long job) =>
        db.First("SELECT * FROM resumes WHERE job_id = $job ORDER BY id DESC LIMIT 1", ReadResume, ("job", job));

    /// <summary>What agents wrote that has no PDF yet. Only the newest version of each job's resume is worth making.</summary>
    public Handout<Resume> ResumesToMake()
    {
        var data = DataId;
        return new(data, Database.Read(db => db.All(
            """
            SELECT * FROM resumes r WHERE state = 'waiting'
               AND NOT EXISTS (SELECT 1 FROM resumes n WHERE n.job_id = r.job_id AND n.id > r.id) ORDER BY id
            """, ReadResume)));
    }

    /// <summary>The resume maker made a PDF. <paramref name="pageFill"/> is how much of the page is used, in percent.</summary>
    public Resume FinishResume(long id, byte[] pdf, int? pageFill, DataId? from = null)
    {
        if (!pdf.AsSpan().StartsWith("%PDF"u8)) throw new Problem("That isn't a PDF");
        return FinishResume(id, from, (db, resume) =>
        {
            var name = ResumeFileName(db, resume);
            try
            {
                var place = PathOf(name);
                Directory.CreateDirectory(Path.GetDirectoryName(place)!);
                WriteWhole(place, file => file.Write(pdf));
                return (name, [], pageFill);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                return (null, [$"CV Scout can't write to the resumes folder ({error.Message}). The user has to fix this, not the resume"], pageFill);
            }
        });
    }

    /// <summary>The resume maker found what has to change first.</summary>
    public Resume FailResume(long id, IReadOnlyCollection<string> problems, DataId? from = null)
    {
        if (problems.Count == 0) throw new Problem("Give the problems");
        return FinishResume(id, from, (_, _) => (null, problems.ToItems(), null));
    }

    private Resume FinishResume(long id, DataId? from, Func<Db, Resume, (string? File, Items<string> Problems, int? Fill)> make) => Database.Write(db =>
    {
        Check(from);
        var resume = Resume(db, id);
        if (resume.State != ResumeState.Waiting) throw new Problem("This resume isn't waiting to be made");
        var (file, problems, fill) = make(db, resume);
        db.Run("UPDATE resumes SET state = $state, problems = $problems, file = $file, page_fill = $fill WHERE id = $id",
            ("state", (file is null ? ResumeState.Failed : ResumeState.Ready).Name()), ("problems", Json.Write(problems)), ("file", file), ("fill", fill),
            ("id", id));
        ResumeChanged(db, resume.JobId);
        return Resume(db, id);
    });

    /// <summary>The employer sees this name. It names the company too, so that nobody uploads another job's resume by mistake.</summary>
    private string ResumeFileName(Db db, Resume resume)
    {
        var job = Job(db, resume.JobId);
        var company = Dashed(job.Company, 40).OrNull() ?? "Job";
        var slug = Dashed($"{job.Company} {job.Title}".ToLowerInvariant(), 60).OrNull() ?? "job";
        // Letters without accents. What is left of other alphabets isn't a name.
        var person = Dashed(string.Concat(PersonName(db).Normalize(NormalizationForm.FormKD).Where(char.IsAscii)), 60);
        var name = person == "" ? $"Resume-{company}.pdf" : $"{person}-Resume-{company}.pdf";
        return string.Create(CultureInfo.InvariantCulture, $"{Now:yyyy-MM-dd}-{slug}-{resume.Id}/{name}");
    }

    private static string Dashed(string text, int limit)
    {
        var words = string.Concat(text.Select(letter => char.IsAsciiLetterOrDigit(letter) ? letter : ' ')).SingleSpaced().Replace(' ', '-');
        return words[..Math.Min(limit, words.Length)].Trim('-');
    }

    /// <summary>The user wants a different resume. An agent makes it on its next run.</summary>
    public Resume SendBackResume(long job, string feedback) => Database.Write(db =>
    {
        OpenJob(db, job);
        var wish = feedback.OrNull() ?? throw new Problem("Say what should change");
        if (ResumeFor(db, job) is not { State: not ResumeState.Waiting } resume) throw new Problem("There is no finished resume to send back");
        db.Run("UPDATE resumes SET state = 'sent_back', feedback = $feedback WHERE id = $id", ("feedback", wish), ("id", resume.Id));
        ResumeChanged(db, job);
        return Resume(db, resume.Id);
    });

    // Drawing finished resumes again

    private const string CanStillBeSent = $"""
        {JobSql.From} WHERE r.state = 'ready' AND a.id IS NULL AND j.closed_at IS NULL AND j.status <> 'rejected'
          AND {JobSql.Progress} NOT IN ('sending', 'check_sent')
        """;

    /// <summary>The finished resumes of jobs that the user can still apply to.</summary>
    public Handout<Resume> FinishedResumes() => Database.Read(db =>
        new Handout<Resume>(DataId, db.All($"SELECT r.* {CanStillBeSent} ORDER BY r.id", ReadResume, Moments)));

    /// <summary>Puts a better drawing of the same resume in place of its file. The words are the same, so what was said about it still counts.</summary>
    public void RedrawResume(long id, byte[] pdf, DataId from) => Database.Write(db =>
    {
        Check(from);
        var file = db.First($"SELECT r.* {CanStillBeSent} AND r.id = $id", ReadResume, [.. Moments, ("id", id)])?.File
            ?? throw new Problem("This resume can't be changed any more");
        WriteWhole(ResumeFile(file), target => target.Write(pdf));
    });

    // Files

    public Items<ResumeFile> ResumeFiles()
    {
        var root = new DirectoryInfo(Folders.Resumes);
        if (!root.Exists) return [];
        return root.EnumerateFiles("*", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = 0 })
            .Select(file => new ResumeFile(Path.GetRelativePath(root.FullName, file.FullName).Replace('\\', '/'), file.Length, file.LastWriteTimeUtc))
            .Where(file => file.Name != "README.md" && !file.Name.Split('/').Any(part => part.StartsWith('.')))
            .OrderBy(file => file.Name, StringComparer.Ordinal).ToItems();
    }

    /// <summary>Where a resume is. The name can't lead out of the folder.</summary>
    public string ResumeFile(string name) => FindResumeFile(name) ?? throw new Problem($"No resume called {name}");

    private string? FindResumeFile(string name) => IsAllowed(name) && PathOf(name) is var path && File.Exists(path) && StaysInside(path) ? path : null;

    private string PathOf(string name) => Path.Combine(Folders.Resumes, Path.Combine(name.Split('/')));

    /// <summary>Whether a name, with "/" between folders, stays inside the resumes folder. On Windows "\" and ":" can lead out of it too.</summary>
    private static bool IsAllowed(string name) => !name.AsSpan().ContainsAny("\\:\0") && !name.Split('/').Any(part => part is "" or "." or "..");

    /// <summary>Whether no link on the way leads out of the resumes folder.</summary>
    private bool StaysInside(string path)
    {
        var root = Path.GetFullPath(Folders.Resumes);
        for (var part = Path.GetFullPath(path); part.Length > root.Length; part = Path.GetDirectoryName(part)!)
        {
            FileSystemInfo info = Directory.Exists(part) ? new DirectoryInfo(part) : new FileInfo(part);
            if (info.LinkTarget is not null && info.ResolveLinkTarget(returnFinalTarget: true)?.FullName.StartsWith(root + Path.DirectorySeparatorChar) != true)
                return false;
        }
        return true;
    }

    /// <summary>Writes next to the place first, so that a file is never there half finished.</summary>
    public static void WriteWhole(string path, Action<FileStream> write)
    {
        var part = $"{path}.{Guid.NewGuid():N}.part";
        try
        {
            using (var file = File.Create(part)) write(file);
            File.Move(part, path, overwrite: true);
        }
        catch
        {
            File.Delete(part);
            throw;
        }
    }
}
