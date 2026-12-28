namespace CVScout.Core;

/// <summary>
/// Screening: an agent takes the place of the employer's software and decides whether a resume gets an interview.
///
/// Only a resume that passes goes on to an application, unless the user overrules it. A verdict is about one version of a resume.
/// </summary>
public sealed partial class Store
{
    /// <summary>How often a resume is written again because it didn't pass. After that, the user decides.</summary>
    public const int Rewrites = 2;

    /// <summary>A job whose finished resume hasn't been screened, with that resume.</summary>
    public (Job Job, Resume Resume) ResumeToScreen(long job) => Database.Read(db => ResumeToScreen(db, job));

    private (Job Job, Resume Resume) ResumeToScreen(Db db, long id)
    {
        var job = OpenJob(db, id);
        if (job.Progress != JobProgress.ToScreen || ResumeFor(db, id) is not { } resume) throw new Problem("This job has no resume that waits to be screened");
        return (job, resume);
    }

    /// <summary>Keep what the screener said about the version it read.</summary>
    public Screening SaveScreening(
        long job, long resume, Verdict verdict, IEnumerable<string> reasons, IEnumerable<string>? changes = null, IEnumerable<Requirement>? requirements = null)
    {
        var why = reasons.Select(reason => reason.OrNull()).OfType<string>().ToItems();
        var wishes = (changes ?? []).Select(change => change.OrNull()).OfType<string>().ToItems();
        var asked = (requirements ?? []).ToItems();
        if (why.Count == 0) throw new Problem("Give the reasons for the verdict");
        if (verdict == Verdict.Improve && wishes.Count == 0) throw new Problem("Say in changes what would make this resume pass");
        if (verdict == Verdict.Unqualified && !asked.Any(item => item is { Required: true, Shown: Core.Shown.No }))
            throw new Problem("\"unqualified\" needs a requirement that is required and that the resume doesn't show");
        if (asked.FirstOrDefault(item => item.Shown != Core.Shown.No && item.Line?.OrNull() is null) is { } unquoted)
            throw new Problem($"Quote the line of the resume that shows \"{unquoted.Name}\"");
        return Database.Write(db =>
        {
            if (ResumeToScreen(db, job).Resume.Id != resume) throw new Problem("The resume has changed. Read it again and screen the new one");
            db.Run(
                """
                INSERT INTO resume_screenings (resume_id, verdict, reasons, changes, requirements, created_at)
                  VALUES ($resume, $verdict, $reasons, $changes, $requirements, $now)
                """,
                ("resume", resume), ("verdict", verdict.Name()), ("reasons", Json.Write(why)), ("changes", Json.Write(wishes)),
                ("requirements", Json.Write(asked)), ("now", Now));
            return ScreeningOf(db, resume)!;
        });
    }

    /// <summary>The user wants to use a resume that didn't pass, as they saw it.</summary>
    public void OverruleScreening(long job, long resume) => Database.Write(db =>
    {
        if (OpenJob(db, job).Progress is not (JobProgress.NeedsRewrite or JobProgress.DecideResume) || ResumeFor(db, job)?.Id != resume)
            throw new Problem("The resume has changed. Look at it again first");
        db.Run("UPDATE resume_screenings SET overruled_at = $now WHERE resume_id = $resume", ("now", Now), ("resume", resume));
    });

    public Screening? ScreeningOf(Db db, long resume) =>
        db.First("SELECT * FROM resume_screenings WHERE resume_id = $resume", ReadScreening, ("resume", resume));

    /// <summary>Why the last resume that was screened didn't pass, also when a newer one failed its checks since.</summary>
    private static Screening? LastRejection(Db db, long job) =>
        db.First(
            "SELECT c.* FROM resume_screenings c JOIN resumes r ON r.id = c.resume_id WHERE r.job_id = $job ORDER BY r.id DESC LIMIT 1", ReadScreening, ("job", job))
            is { Verdict: not Verdict.Interview, OverruledAt: null } last ? last : null;

    private static Screening ReadScreening(Row row) => new(
        row.Id("resume_id"), row.Choice<Verdict>("verdict"), row.List<string>("reasons"), row.List<string>("changes"), row.List<Requirement>("requirements"),
        row.TimeOrNull("overruled_at"), row.Time("created_at"));
}
