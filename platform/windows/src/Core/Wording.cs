using System.Globalization;

namespace CVScout.Core;

public static class Wording
{
    /// <summary>What each rating means, from 0.</summary>
    public static readonly Items<string> Fits = ["0 · Not rated yet", "1 · Long shot", "2 · Hard", "3 · Fair chance", "4 · Likely", "5 · Easy"];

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

    extension(JobProgress progress)
    {
        public string Label => progress switch
        {
            JobProgress.NeedsResume => "Needs resume",
            JobProgress.MakingResume => "Making resume",
            JobProgress.ResumeProblem => "Resume problem",
            JobProgress.ResumeReady => "Resume ready",
            JobProgress.NeedsYou => "Needs you",
            JobProgress.ToApprove => "To approve",
            JobProgress.Approved => "Approved",
            JobProgress.Sending => "Sending",
            JobProgress.CheckSent => "Check if sent",
            _ => "Applied",
        };

        /// <summary>Whether it waits for the user, not for an agent.</summary>
        public bool IsYours => progress is JobProgress.NeedsYou or JobProgress.ToApprove or JobProgress.CheckSent;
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
