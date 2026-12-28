using System.Globalization;

namespace CVScout.Core;

public static class Wording
{
    /// <summary>What each rating means, from 0.</summary>
    public static readonly Items<string> Fits = ["0 · Not rated yet", "1 · Long shot", "2 · Hard", "3 · Fair chance", "4 · Likely", "5 · Easy"];

    /// <summary>Such as "2161", "13K" or "1.2M", to fit in a circle.</summary>
    public static string Short(this int number) => number switch
    {
        < 10_000 => number.ToString(CultureInfo.InvariantCulture),
        < 999_500 => (number / 1000.0).ToString("0K", CultureInfo.InvariantCulture),
        _ => (number / 1_000_000.0).ToString("0.#M", CultureInfo.InvariantCulture),
    };

    /// <summary>Such as "1 job" or "2,000 jobs".</summary>
    public static string Of(this int number, string thing) => $"{number.Grouped()} {thing}{(number == 1 ? "" : "s")}";

    /// <summary>Such as "24.1 MB".</summary>
    public static string FileSize(this long bytes) => bytes switch
    {
        < 1000 => $"{bytes} bytes",
        < 1_000_000 => $"{(bytes / 1000.0).ToString("0", CultureInfo.InvariantCulture)} KB",
        < 1_000_000_000 => $"{(bytes / 1e6).ToString("0.0", CultureInfo.InvariantCulture)} MB",
        _ => $"{(bytes / 1e9).ToString("0.00", CultureInfo.InvariantCulture)} GB",
    };

    extension(DateTimeOffset time)
    {
        /// <summary>Such as "Dec 25", with the year when it's another one.</summary>
        public string Day(DateTimeOffset now)
        {
            var (day, today) = (time.ToLocalTime(), now.ToLocalTime());
            return day.ToString(day.Year == today.Year ? "MMM d" : "MMM d, yyyy", CultureInfo.InvariantCulture);
        }

        /// <summary>Such as "3 h ago", short enough for a column.</summary>
        public string Ago(DateTimeOffset now) => (now - time) switch
        {
            { TotalMinutes: < 1 } => "just now",
            { TotalHours: < 1 } gone => $"{(int)gone.TotalMinutes} min ago",
            { TotalDays: < 1 } gone => $"{(int)gone.TotalHours} h ago",
            { TotalDays: < 31 } gone => $"{(int)gone.TotalDays} d ago",
            _ => time.Day(now),
        };
    }

    extension(Workplace workplace)
    {
        public string Label => workplace switch { Workplace.Remote => "Remote", Workplace.Hybrid => "Hybrid", _ => "On-site" };
    }

    extension(IJobFacts job)
    {
        /// <summary>Some postings only say it in the location.</summary>
        public string? WorkMode => job.Workplace?.Label ?? (Database.IsRemote(null, job.Location) ? Workplace.Remote.Label : null);

        public string Place
        {
            get
            {
                var mode = job.Workplace?.Label;
                if (job.Location is not { } location) return mode ?? "Location not stated";
                return mode is null || location.Contains(mode, StringComparison.OrdinalIgnoreCase) ? location : $"{location} · {mode}";
            }
        }

        /// <summary>Such as "$120k–$150k".</summary>
        public string? Pay
        {
            get
            {
                static string Thousands(int pay) => $"${(int)Math.Round(pay / 1000.0, MidpointRounding.AwayFromZero)}k";
                if (job is { PayMin: { } from, PayMax: { } to }) return $"{Thousands(from)}–{Thousands(to)}";
                return (job.PayMin ?? job.PayMax) is { } pay ? Thousands(pay) : null;
            }
        }

        /// <summary>Whether every word is in the company, title or location.</summary>
        public bool Matches(string search)
        {
            var text = $"{job.Company} {job.Title} {job.Location}".ToLowerInvariant();
            return search.ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).All(text.Contains);
        }
    }

    extension(JobStage stage)
    {
        /// <summary>Whether the user can still be deciding about these jobs, so they can be to review, held or interesting.</summary>
        public bool IsBeforeResume => stage is JobStage.Found or JobStage.Rated or JobStage.BadFit;

        /// <summary>Whether these jobs have a resume and are still on their way to being sent.</summary>
        public bool IsUnderway => stage is JobStage.ResumeMade or JobStage.ResumeNeedsWork or JobStage.Screened
            or JobStage.ToApprove or JobStage.NeedsAttention or JobStage.Approved;

        public string Label => stage switch
        {
            JobStage.Found => "Found",
            JobStage.NotInterested => "Not interested",
            JobStage.Rated => "Rated",
            JobStage.BadFit => "Bad fit",
            JobStage.ResumeMade => "Resume made",
            JobStage.ResumeNeedsWork => "Resume needs work",
            JobStage.Screened => "Screened",
            JobStage.NeedsAttention => "Needs attention",
            JobStage.ToApprove => "Applications ready for approval",
            JobStage.Approved => "Approved",
            JobStage.Applied => "Applied",
            JobStage.NoInterview => "No interview",
            JobStage.Interview => "Interview",
            JobStage.NoOffer => "No offer",
            JobStage.Offer => "Offer",
            _ => "Withdrawn",
        };

        /// <summary>The command that has an agent move these jobs on, if there is one.</summary>
        public string? Command => stage switch
        {
            JobStage.Found => "/cv-rate-jobs",
            JobStage.Rated or JobStage.ResumeNeedsWork => "/cv-make-resumes",
            JobStage.ResumeMade => "/cv-screen-resumes",
            JobStage.Screened => "/cv-prepare-applications",
            JobStage.Approved => "/cv-submit-applications",
            JobStage.Applied => "/cv-check-email",
            _ => null,
        };

        public string Meaning => stage switch
        {
            JobStage.Found => "Not rated yet",
            JobStage.NotInterested => "Turned down by the filter, an agent or you, or taken down before you applied",
            JobStage.Rated => "A fit of 3 or higher, and no resume yet",
            JobStage.BadFit => "A fit of 1 or 2, and no resume",
            JobStage.ResumeMade => "Has a resume that isn’t screened yet",
            JobStage.ResumeNeedsWork => "The resume wouldn’t get an interview, failed its checks, or was sent back by you",
            JobStage.Screened => "The resume would get an interview, or you use it anyway, and there is no application yet",
            JobStage.NeedsAttention => "The application waits for an answer or a check from you",
            JobStage.ToApprove => "The application waits for your approval",
            JobStage.Approved => "You approved the application, and it isn’t sent yet",
            JobStage.Applied => "Sent, and no answer yet",
            JobStage.NoInterview => "Turned down without an interview",
            JobStage.Interview => "Invited to an interview, and no decision yet",
            JobStage.NoOffer => "Turned down after an interview",
            JobStage.Offer => "You got an offer",
            _ => "You pulled out after applying",
        };

        public string WhenEmpty => stage switch
        {
            JobStage.Found => "Every job found so far has been rated.",
            JobStage.NotInterested => "No job has been turned down.",
            JobStage.Rated => "No job with a fit of 3 or higher is waiting for a resume.",
            JobStage.BadFit => "No job has a fit of 1 or 2.",
            JobStage.ResumeMade => "No resume is waiting to be screened.",
            JobStage.ResumeNeedsWork => "No resume needs work.",
            JobStage.Screened => "No job with a screened resume is waiting for its application to be prepared.",
            JobStage.NeedsAttention => "No application needs anything from you.",
            JobStage.ToApprove => "No application is waiting for your approval.",
            JobStage.Approved => "No approved application is waiting to be sent.",
            JobStage.Applied => "No application is waiting for an answer.",
            JobStage.NoInterview => "No application was turned down without an interview.",
            JobStage.Interview => "No interviews at the moment.",
            JobStage.NoOffer => "No interview ended without an offer.",
            JobStage.Offer => "No offers yet.",
            _ => "You haven’t withdrawn an application.",
        };
    }

    extension(JobProgress progress)
    {
        public string Label => progress switch
        {
            JobProgress.NeedsResume => "Needs resume",
            JobProgress.MakingResume => "Making resume",
            JobProgress.ResumeProblem => "Resume problem",
            JobProgress.ToScreen => "To screen",
            JobProgress.NeedsRewrite => "Needs rewrite",
            JobProgress.DecideResume => "Your call",
            JobProgress.ResumeReady => "Resume ready",
            JobProgress.NeedsYou => "Needs you",
            JobProgress.ToApprove => "To approve",
            JobProgress.Approved => "Approved",
            JobProgress.Sending => "Sending",
            JobProgress.CheckSent => "Check if sent",
            _ => "Applied",
        };

        /// <summary>Whether it waits for the user, not for an agent.</summary>
        public bool IsYours => progress is JobProgress.DecideResume or JobProgress.NeedsYou or JobProgress.ToApprove or JobProgress.CheckSent;
    }

    extension(Attention attention)
    {
        public string Label => attention switch
        {
            Attention.SecurityCode => "Security code",
            Attention.AccountNeeded => "Account needed",
            Attention.ApplicationLimit => "Too many applications",
            Attention.Questions => "Questions to answer",
            Attention.AntiAi => "Anti-AI challenge",
            Attention.CheckSent => "Check if sent",
            _ => "Other",
        };
    }

    extension(AccountState state)
    {
        public string Label => state switch
        {
            AccountState.New => "Not made yet",
            AccountState.Waiting => "Waiting for the email to confirm",
            AccountState.Working => "Works",
            _ => "Needs you",
        };
    }

    extension(Outcome outcome)
    {
        public string Label => outcome switch
        {
            Outcome.NoResponse => "No response",
            Outcome.Interviewing => "Interviewing",
            Outcome.NoInterview => "No interview",
            Outcome.NoOffer => "No offer",
            Outcome.Offer => "Offer",
            _ => "Withdrawn",
        };

        public bool IsActive => outcome is Outcome.NoResponse or Outcome.Interviewing;
    }

    extension(Stage stage)
    {
        public string Label => stage switch
        {
            Stage.Applied => "Applied",
            Stage.PhoneScreen => "Phone screen",
            Stage.Final => "Final round",
            _ => $"Round {stage - Stage.PhoneScreen}",
        };

        /// <summary>The results that make sense for how far an application got.</summary>
        public Items<Outcome> Outcomes => stage == Stage.Applied
            ? [Outcome.NoResponse, Outcome.NoInterview, Outcome.Offer, Outcome.Withdrawn]
            : [Outcome.Interviewing, Outcome.NoResponse, Outcome.NoOffer, Outcome.Offer, Outcome.Withdrawn];
    }

    extension(Draft draft)
    {
        /// <summary>For sorting, in the same order as the list of jobs: by progress, and those that need the same from the user together.</summary>
        public int Standing => (int)(draft.Progress ?? JobProgress.Applied) * 10 + (int)(draft.Attention ?? 0);

        public string LeftToDo
        {
            get
            {
                if (draft.Progress == JobProgress.CheckSent) return "Find out whether it was sent";
                if (draft.Progress != JobProgress.NeedsYou) return draft.Note ?? "";
                var count = draft.Missing.Count;
                var questions = count == 0 ? null : $"Answer {count} {(count == 1 ? "question" : "questions")}";
                return string.Join(". ", new[] { questions, draft.Blocker }.OfType<string>());
            }
        }

        /// <summary>Whether the user can still change it.</summary>
        public bool IsEditable => draft.Progress is JobProgress.NeedsYou or JobProgress.ToApprove or JobProgress.Approved;
    }
}
