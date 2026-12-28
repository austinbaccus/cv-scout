using System.Globalization;

namespace CVScout.Core;

public sealed partial class Store
{
    public Stats Stats(TimeZoneInfo? timeZone = null) => Database.Read(db => Stats(db, timeZone ?? TimeZoneInfo.Local));

    public Stats Stats(Db db, TimeZoneInfo timeZone)
    {
        DateOnly Day(DateTimeOffset time) => DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(time, timeZone).DateTime);
        static string Written(DateOnly day) => day.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

        var applications = db.All("SELECT stage, outcome, applied_at FROM applications",
            row => (Stage: row.Choice<Stage>("stage"), Outcome: row.Choice<Outcome>("outcome"), Day: Day(row.Time("applied_at"))));
        var jobs = db.First(
            $"""
            SELECT count(*) FILTER (WHERE {JobSql.List(JobList.Accepted)}) AS to_apply, count(*) FILTER (WHERE {JobSql.List(JobList.New)}) AS to_review,
              count(*) FILTER (WHERE {JobSql.List(JobList.Held)}) AS held,
              count(*) FILTER (WHERE j.decided_by IS NOT 'filter' AND j.found_at > $week) AS found_this_week, count(*) AS read
            FROM jobs j LEFT JOIN applications a ON a.job_id = j.id
            """,
            row => new JobStats(row.Number("to_apply"), row.Number("to_review"), row.Number("held"), row.Number("found_this_week"), row.Number("read")),
            Moments)!;
        var sources = db.First(
            """
            SELECT count(*) AS total, count(*) FILTER (WHERE enabled) AS enabled,
              count(*) FILTER (WHERE enabled AND last_error IS NOT NULL) AS failing FROM sources
            """, row => new SourceStats(row.Number("total"), row.Number("enabled"), row.Number("failing")))!;

        var today = Day(Now);
        return new(
            applications.Count,
            applications.Count(application => application.Day > today.AddDays(-7) && application.Day <= today),
            applications.Count(application => application.Stage != Stage.Applied),
            Enum.GetValues<Outcome>().ToDictionary(outcome => outcome, outcome => applications.Count(application => application.Outcome == outcome)),
            Enum.GetValues<Stage>().Select(stage => new StageCount(stage, applications.Count(application => application.Stage >= stage))).ToItems(),
            applications.CountBy(application => application.Day).OrderBy(day => day.Key).Select(day => new DayCount(Written(day.Key), day.Value)).ToItems(),
            Written(today), jobs, sources);
    }
}
