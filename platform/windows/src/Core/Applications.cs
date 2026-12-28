namespace CVScout.Core;

public sealed partial class Store
{
    private const string ApplicationSql = """
        SELECT a.*, j.company, j.title, j.location, j.workplace, j.pay_min, j.pay_max, j.url, j.apply_url, j.closed_at, j.fit,
          s.name AS source_name
        FROM applications a JOIN jobs j ON j.id = a.job_id LEFT JOIN sources s ON s.id = j.source_id
        """;

    public Items<Application> Applications(ApplicationList list = ApplicationList.Active) => Database.Read(db => Applications(db, list));

    /// <summary>For agents. Every word has to be in the company, the title or the notes.</summary>
    public Items<Application> SearchApplications(string query, ApplicationList list = ApplicationList.Active)
    {
        var words = query.ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        return Applications(list).Where(application =>
        {
            var text = $"{application.Company} {application.Title} {application.Notes}".ToLowerInvariant();
            return words.All(text.Contains);
        }).ToItems();
    }

    public Items<Application> Applications(Db db, ApplicationList list)
    {
        var filter = list switch
        {
            ApplicationList.Active => "a.outcome IN ('no_response', 'interviewing')",
            ApplicationList.Decided => "a.outcome NOT IN ('no_response', 'interviewing')",
            _ => "1",
        };
        return Applications(db, $"WHERE {filter} ORDER BY a.applied_at DESC, a.id DESC");
    }

    public Application Application(long id) => Database.Read(db => Application(db, id));

    private static Application Application(Db db, long id) =>
        Applications(db, "WHERE a.id = $id", ("id", id)).FirstOrDefault() ?? throw new Problem("No such application");

    private static Items<Application> Applications(Db db, string sql, params ReadOnlySpan<(string, object?)> values)
    {
        var found = db.All($"{ApplicationSql} {sql}", Core.Application.From, values);
        var events = db.All(
            """
            SELECT application_id, stage, outcome, at FROM application_events
             WHERE application_id IN (SELECT value FROM json_each($ids)) ORDER BY at, id
            """,
            row => (Application: row.Id("application_id"), Event: new ApplicationEvent(row.Choice<Stage>("stage"), row.Choice<Outcome>("outcome"), row.Time("at"))),
            ("ids", Json.Write(found.Select(application => application.Id)))).ToLookup(row => row.Application, row => row.Event);
        return found.Select(application => application with { Events = events[application.Id].ToItems() }).ToItems();
    }

    /// <summary>Record that the user applied to a job. This never sends anything.</summary>
    public Application AddApplication(long job, string? resume = null, string notes = "", DateTimeOffset? appliedAt = null) =>
        Database.Write(db => AddApplication(db, job, notes, resume, appliedAt));

    private Application AddApplication(Db db, long job, string notes, string? resume = null, DateTimeOffset? appliedAt = null)
    {
        Job(db, job);
        var file = CheckedResume(resume) ?? CurrentResume(db, job);
        var added = db.Run(
            """
            INSERT INTO applications (job_id, resume, notes, applied_at, updated_at) VALUES ($job, $resume, $notes, $at, $now)
              ON CONFLICT (job_id) DO NOTHING
            """, ("job", job), ("resume", file), ("notes", notes), ("at", appliedAt ?? Now), ("now", Now));
        if (added == 0) throw new Problem("There is already an application for this job");
        var id = db.LastId;
        AddEvent(db, id, Stage.Applied, Outcome.NoResponse, appliedAt ?? Now);
        db.Run("UPDATE jobs SET status = 'accepted', decided_by = 'user' WHERE id = $job AND status <> 'accepted'", ("job", job));
        return Application(db, id);
    }

    private static void AddEvent(Db db, long id, Stage stage, Outcome outcome, DateTimeOffset at) => db.Run(
        "INSERT INTO application_events (application_id, stage, outcome, at) VALUES ($id, $stage, $outcome, $at)",
        ("id", id), ("stage", stage.Name()), ("outcome", outcome.Name()), ("at", at));

    private string? CheckedResume(string? name)
    {
        if (string.IsNullOrEmpty(name)) return null;
        ResumeFile(name);
        return name;
    }

    /// <summary>The resume made for this job, if there is one.</summary>
    private string? CurrentResume(Db db, long job) =>
        ResumeFor(db, job) is { State: ResumeState.Ready, File: { } file } && FindResumeFile(file) is not null ? file : null;

    /// <summary>Combine a change with the current state, keeping stage and outcome consistent with each other.</summary>
    internal static (Stage Stage, Outcome Outcome) NextState(Stage stage, Outcome outcome, Stage? newStage, Outcome? newOutcome)
    {
        var next = newStage ?? stage;
        var interviewed = next != Stage.Applied;
        return newOutcome switch
        {
            // Reaching an interview means they answered. Undoing that brings back the waiting state.
            null when newStage is not null && interviewed && outcome is Outcome.NoResponse or Outcome.NoInterview => (next, Outcome.Interviewing),
            null when newStage is not null && !interviewed && outcome is Outcome.Interviewing or Outcome.NoOffer => (next, Outcome.NoResponse),
            null => (next, outcome),
            Outcome.NoInterview when interviewed => throw new Problem("This one got an interview, so record it as no offer instead"),
            Outcome.Interviewing or Outcome.NoOffer when !interviewed => throw new Problem("Set how far the interviews got first"),
            { } result => (next, result),
        };
    }

    public Application ChangeApplication(
        long id, Stage? stage = null, Outcome? outcome = null, string? notes = null, string? resume = null, DateTimeOffset? appliedAt = null) =>
        Database.Write(db =>
        {
            var file = CheckedResume(resume);
            var current = Application(db, id);
            var next = NextState(current.Stage, current.Outcome, stage, outcome);
            db.Run(
                """
                UPDATE applications SET stage = $stage, outcome = $outcome, notes = coalesce($notes, notes), resume = coalesce($resume, resume),
                  applied_at = coalesce($at, applied_at), updated_at = $now WHERE id = $id
                """,
                ("stage", next.Stage.Name()), ("outcome", next.Outcome.Name()), ("notes", notes), ("resume", file), ("at", appliedAt), ("now", Now),
                ("id", id));
            if (next != (current.Stage, current.Outcome)) AddEvent(db, id, next.Stage, next.Outcome, Now);
            return Application(db, id);
        });

    /// <summary>Undo a mistaken "I applied". The job goes back to the queue.</summary>
    public void RemoveApplication(long id) => Database.Write(db =>
    {
        var application = Application(db, id);
        db.Run("DELETE FROM applications WHERE id = $id", ("id", id));
        // Whatever was approved before, sending it now needs a new approval.
        db.Run(
            """
            UPDATE drafts SET state = 'ready', version = version + 1, approved_at = NULL
             WHERE job_id = $job AND state IN ('approved', 'sending', 'unknown', 'sent') AND blocker IS NULL AND json_array_length(missing) = 0
            """, ("job", application.JobId));
    });
}
