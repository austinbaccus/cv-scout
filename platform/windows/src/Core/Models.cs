using System.Text.Json.Serialization;

namespace CVScout.Core;

/// <summary>Who decided something.</summary>
public enum Decider { Filter, Agent, User }

public enum Workplace { Remote, Hybrid, Onsite }

public enum SourceKind { Company, Board }

/// <summary>Who reads a site. Detect means that the finder still has to find out.</summary>
public enum SourceReader { Detect, Finder, Agent }

public sealed record Source
{
    public required long Id { get; init; }
    public required string Name { get; init; }
    public required string Url { get; init; }
    public required bool Enabled { get; init; }
    public string? Feed { get; init; }
    public string? Board { get; init; }
    public bool CheckRequested { get; init; }
    public DateTimeOffset? LastCheckedAt { get; init; }
    public string? LastError { get; init; }
    public DateTimeOffset CreatedAt { get; init; }
    public SourceReader Reader { get; init; }
    public SourceKind Kind { get; init; }
    public bool Imported { get; init; }
    public string? Industry { get; init; }
    public int? Listed { get; init; }
    public int OpenJobs { get; init; }

    internal static Source From(Row row) => new()
    {
        Id = row.Id("id"), Name = row.Text("name"), Url = row.Text("url"), Enabled = row.Flag("enabled"), Feed = row.TextOrNull("feed"),
        Board = row.TextOrNull("board"), CheckRequested = row.Flag("check_requested"), LastCheckedAt = row.TimeOrNull("last_checked_at"),
        LastError = row.TextOrNull("last_error"), CreatedAt = row.Time("created_at"), Reader = row.Choice<SourceReader>("reader"),
        Kind = row.Choice<SourceKind>("kind"), Imported = row.Flag("imported"), Industry = row.TextOrNull("industry"),
        Listed = row.NumberOrNull("listed"), OpenJobs = row.Number("open_jobs"),
    };
}

public sealed record Candidate(long Id, string Feed, string Board, string? Name, string? Industry);

/// <summary>A company board that the finder has learned of.</summary>
public sealed record FoundBoard(string Feed, string Board, string? Name = null, string? Industry = null);

public sealed record CandidateTotals(int Known, int Unchecked, int Added, DateTimeOffset? LastSearchAt);

public sealed record SourceTrouble(string Name, string Problem);

public sealed record FinderProgress(int Waiting, DateTimeOffset? LastReadAt, Items<SourceTrouble> Problems);

public enum JobStatus { New, Accepted, Rejected }

/// <summary>The circles on the Jobs page, in the order it happens. Every job is in exactly one of them.</summary>
public enum JobStage
{
    Found, NotInterested, Rated, BadFit, ResumeMade, ResumeNeedsWork, Screened, ToApprove, NeedsAttention, Approved, Applied,
    NoInterview, Interview, NoOffer, Offer, Withdrawn,
}

/// <summary>How many jobs are in each circle.</summary>
public sealed record StageCounts(Items<int> Numbers)
{
    public int this[JobStage stage] => Numbers[(int)stage];
}

/// <summary>Ways to look at the jobs of a circle, and All. Accepted has the jobs still to apply to that someone picked or that have a resume.</summary>
public enum JobList { New, Held, Accepted, Rejected, All }

/// <summary>Where a job that wasn't turned down stands on its way to being sent, in the order it happens.</summary>
public enum JobProgress
{
    NeedsResume, MakingResume, ResumeProblem, ToScreen,

    /// <summary>It didn't pass the screening, and an agent can improve it.</summary>
    NeedsRewrite,

    /// <summary>It didn't pass the screening, and another version wouldn't help.</summary>
    DecideResume,
    ResumeReady, NeedsYou, ToApprove, Approved, Sending, CheckSent, Applied,
}

/// <summary>Why an application waits for the user, in the order that the lists sort by. An agent says which kind of blocker there is.</summary>
public enum Attention
{
    SecurityCode, AccountNeeded, ApplicationLimit,

    /// <summary>Nothing is in the way but questions, so an agent never says this one.</summary>
    Questions,
    AntiAi, Other,

    /// <summary>It may have been sent. That isn't a blocker either.</summary>
    CheckSent,
}

/// <summary>What a job, a prepared application and a sent one have in common.</summary>
public interface IJobFacts
{
    string Company { get; }
    string Title { get; }
    string? Location { get; }
    Workplace? Workplace { get; }
    int? PayMin { get; }
    int? PayMax { get; }
}

public sealed record Job : IJobFacts
{
    public required long Id { get; init; }
    public long? SourceId { get; init; }
    public string? SourceName { get; init; }
    public required string Url { get; init; }
    public string? ApplyUrl { get; init; }
    public required string Company { get; init; }
    public required string Title { get; init; }
    public string? Location { get; init; }
    public Workplace? Workplace { get; init; }
    public int? PayMin { get; init; }
    public int? PayMax { get; init; }
    public bool Preferred { get; init; }
    public JobStatus Status { get; init; }
    public Decider? DecidedBy { get; init; }
    public int? Rank { get; init; }
    public string? Reason { get; init; }
    public DateTimeOffset? PostedAt { get; init; }
    public DateTimeOffset FoundAt { get; init; }
    public DateTimeOffset? ClosedAt { get; init; }
    public int Fit { get; init; }
    public string? FitReason { get; init; }
    public Decider? FitBy { get; init; }
    public long? ApplicationId { get; init; }

    /// <summary>The file that went out with its application. Not there when the user applied with one that CV Scout doesn't have.</summary>
    public string? SentResume { get; init; }
    public JobProgress? Progress { get; init; }

    /// <summary>Only there while its application waits for the user.</summary>
    public Attention? Attention { get; init; }

    /// <summary>Only there when one job is asked for, because it can be long.</summary>
    public string? Description { get; init; }

    internal static Job From(Row row) => new()
    {
        Id = row.Id("id"), SourceId = row.IdOrNull("source_id"), SourceName = row.TextOrNull("source_name"), Url = row.Text("url"),
        ApplyUrl = row.TextOrNull("apply_url"), Company = row.Text("company"), Title = row.Text("title"), Location = row.TextOrNull("location"),
        Workplace = row.ChoiceOrNull<Workplace>("workplace"), PayMin = row.NumberOrNull("pay_min"), PayMax = row.NumberOrNull("pay_max"),
        Preferred = row.Flag("preferred"), Status = row.Choice<JobStatus>("status"), DecidedBy = row.ChoiceOrNull<Decider>("decided_by"),
        Rank = row.NumberOrNull("rank"), Reason = row.TextOrNull("reason"), PostedAt = row.TimeOrNull("posted_at"),
        FoundAt = row.Time("found_at"), ClosedAt = row.TimeOrNull("closed_at"), Fit = row.Number("fit"), FitReason = row.TextOrNull("fit_reason"),
        FitBy = row.ChoiceOrNull<Decider>("fit_by"), ApplicationId = row.IdOrNull("application_id"),
        SentResume = row.TextOrNull("sent_resume"), Progress = row.ChoiceOrNull<JobProgress>("progress"), Attention = row.ChoiceOrNull<Attention>("attention"),
    };
}

public sealed record JobPage(int Total, int Offset, Items<Job> Items);

/// <summary>What each column of the Jobs page sorts by. Best is the order of the queue.</summary>
public enum JobSort { Best, Title, Company, Location, Workplace, Pay, Posted, Fit, Progress }

public sealed record JobQuery(JobList List = JobList.Accepted)
{
    public string Search { get; init; } = "";
    public int Limit { get; init; } = 50;
    public int Offset { get; init; }
    public JobSort Sort { get; init; }
    public bool Descending { get; init; }
    public bool? Remote { get; init; }
    public int? MinFit { get; init; }
    public int? MaxFit { get; init; }
    public JobProgress? Progress { get; init; }
    public JobStage? Stage { get; init; }
    public Attention? Attention { get; init; }
}

public sealed record SavedPosting(string Url, JobStatus Status, bool Open);

public sealed record SaveCounts(int Added, int ToReview, int Updated, int Duplicates, int Closed, int Invalid, int Skipped);

/// <summary>A step that an agent does.</summary>
public enum AgentStep { Rate, Resume, Screen, Prepare, Submit }

/// <summary>A job that's ready for a step. Employers cap how many applications they take from one person.</summary>
/// <param name="Screening">Why the last resume that was screened didn't pass. Only there when the job needs a new one.</param>
public sealed record ReadyJob(Job Job, Items<string> ResumeProblems, string? ResumeFeedback, int OthersAtCompany, Screening? Screening);

public enum ResumeState { Waiting, Ready, Failed, SentBack }

/// <summary><paramref name="Content"/> is the JSON the agent wrote.</summary>
public sealed record Resume(
    long Id, long JobId, string Content, ResumeState State, Items<string> Problems, string? File, int? PageFill, string? Feedback, DateTimeOffset CreatedAt);

public enum Verdict
{
    Interview,

    /// <summary>No interview, and a better resume could change that.</summary>
    Improve,

    /// <summary>No interview, because the user doesn't have something that the job requires.</summary>
    Unqualified,
}

/// <summary>How well a resume shows a requirement.</summary>
public enum Shown { Yes, Weakly, No }

/// <summary>Something the posting asks for, and how well the resume shows it.</summary>
/// <param name="Required">False for what is only nice to have.</param>
/// <param name="Line">The words on the resume that show it.</param>
public sealed record Requirement([property: JsonPropertyName("requirement")] string Name, Shown Shown, bool Required = true, string? Line = null);

/// <summary>What an agent in the place of the employer's screening software said about one version of a resume.</summary>
/// <param name="Changes">What would change the verdict.</param>
/// <param name="OverruledAt">When the user chose to use the resume anyway.</param>
public sealed record Screening(
    long ResumeId, Verdict Verdict, Items<string> Reasons, Items<string> Changes, Items<Requirement> Requirements, DateTimeOffset? OverruledAt,
    DateTimeOffset CreatedAt);

public enum DraftState { NeedsUser, Ready, Approved, Sending, Unknown, Sent }

/// <summary>Where an answer on a form came from.</summary>
public enum AnswerSource
{
    [JsonStringEnumMemberName("application-answers")] ApplicationAnswers,
    Experience,
    Profile,
    Posting,
    [JsonStringEnumMemberName("saved-answers")] SavedAnswers,
    Written,
    User,
}

public sealed record FormAnswer(string Question, string Answer, AnswerSource Source);

/// <summary>A question on a form that only the user can answer.</summary>
/// <param name="Options">What the form offers to choose from, if it does.</param>
/// <param name="Why">Why an agent can't answer it.</param>
public sealed record MissingAnswer(string Question, bool Required = true, Items<string>? Options = null, string? Why = null)
{
    public Items<string> Options { get; init; } = Options ?? [];
}

public sealed record Draft : IJobFacts
{
    public required long JobId { get; init; }
    public required string FormUrl { get; init; }
    public required Items<FormAnswer> Answers { get; init; }
    public required Items<MissingAnswer> Missing { get; init; }
    public string? Blocker { get; init; }
    public Attention? BlockerKind { get; init; }
    public required DraftState State { get; init; }
    public required int Version { get; init; }
    public string? Note { get; init; }
    public DateTimeOffset? ApprovedAt { get; init; }
    public DateTimeOffset? StartedAt { get; init; }
    public DateTimeOffset UpdatedAt { get; init; }
    public required string Company { get; init; }
    public required string Title { get; init; }
    public string? Location { get; init; }
    public Workplace? Workplace { get; init; }
    public int? PayMin { get; init; }
    public int? PayMax { get; init; }
    public required string Url { get; init; }
    public DateTimeOffset? ClosedAt { get; init; }
    public int Fit { get; init; }
    public string? Resume { get; init; }
    public JobProgress? Progress { get; init; }
    public Attention? Attention { get; init; }

    internal static Draft From(Row row) => new()
    {
        JobId = row.Id("job_id"), FormUrl = row.Text("form_url"), Answers = row.List<FormAnswer>("answers"), Missing = row.List<MissingAnswer>("missing"),
        Blocker = row.TextOrNull("blocker"), BlockerKind = row.ChoiceOrNull<Attention>("blocker_kind"), State = row.Choice<DraftState>("state"), Version = row.Number("version"), Note = row.TextOrNull("note"),
        ApprovedAt = row.TimeOrNull("approved_at"), StartedAt = row.TimeOrNull("started_at"), UpdatedAt = row.Time("updated_at"),
        Company = row.Text("company"), Title = row.Text("title"), Location = row.TextOrNull("location"),
        Workplace = row.ChoiceOrNull<Workplace>("workplace"), PayMin = row.NumberOrNull("pay_min"), PayMax = row.NumberOrNull("pay_max"),
        Url = row.Text("url"), ClosedAt = row.TimeOrNull("closed_at"), Fit = row.Number("fit"), Resume = row.TextOrNull("resume"),
        Progress = row.ChoiceOrNull<JobProgress>("progress"), Attention = row.ChoiceOrNull<Attention>("attention"),
    };
}

public sealed record SavedAnswer(string Question, string Answer, DateTimeOffset At, string? Company = null);

/// <summary>What came of sending an application.</summary>
public enum SubmissionResult { Sent, Unknown, NotSent }

/// <summary>How far an application got. The numbers are the steps: 0 for applied, up to 7 for the final round.</summary>
public enum Stage { Applied, PhoneScreen, Round1, Round2, Round3, Round4, Round5, Final }

public enum Outcome { NoResponse, Interviewing, NoInterview, NoOffer, Offer, Withdrawn }

public enum ApplicationList { Active, Decided, All }

public sealed record ApplicationEvent(Stage Stage, Outcome Outcome, DateTimeOffset At);

public sealed record Application : IJobFacts
{
    public required long Id { get; init; }
    public required long JobId { get; init; }
    public required Stage Stage { get; init; }
    public required Outcome Outcome { get; init; }
    public string? Resume { get; init; }
    public required string Notes { get; init; }
    public required DateTimeOffset AppliedAt { get; init; }
    public DateTimeOffset UpdatedAt { get; init; }
    public required string Company { get; init; }
    public required string Title { get; init; }
    public string? Location { get; init; }
    public Workplace? Workplace { get; init; }
    public int? PayMin { get; init; }
    public int? PayMax { get; init; }
    public required string Url { get; init; }
    public string? ApplyUrl { get; init; }
    public DateTimeOffset? ClosedAt { get; init; }
    public int Fit { get; init; }
    public string? SourceName { get; init; }
    public Items<ApplicationEvent> Events { get; init; } = [];

    internal static Application From(Row row) => new()
    {
        Id = row.Id("id"), JobId = row.Id("job_id"), Stage = row.Choice<Stage>("stage"), Outcome = row.Choice<Outcome>("outcome"),
        Resume = row.TextOrNull("resume"), Notes = row.Text("notes"), AppliedAt = row.Time("applied_at"), UpdatedAt = row.Time("updated_at"),
        Company = row.Text("company"), Title = row.Text("title"), Location = row.TextOrNull("location"),
        Workplace = row.ChoiceOrNull<Workplace>("workplace"), PayMin = row.NumberOrNull("pay_min"), PayMax = row.NumberOrNull("pay_max"),
        Url = row.Text("url"), ApplyUrl = row.TextOrNull("apply_url"), ClosedAt = row.TimeOrNull("closed_at"), Fit = row.Number("fit"),
        SourceName = row.TextOrNull("source_name"),
    };
}

/// <summary><paramref name="Date"/> is such as 2026-12-25, in the time zone that was asked for.</summary>
public sealed record DayCount(string Date, int Count);

public sealed record JobStats(int ToApply, int ToReview, int Held, int FoundThisWeek, int Read);

public sealed record SourceStats(int Total, int Enabled, int Failing);

/// <summary>How many applications got at least as far as a stage.</summary>
public sealed record StageCount(Stage Stage, int Count);

public sealed record Stats(
    int Applications, int ApplicationsThisWeek, int Interviews, IReadOnlyDictionary<Outcome, int> Outcomes, Items<StageCount> Reached,
    Items<DayCount> PerDay, string Today, JobStats Jobs, SourceStats Sources);
