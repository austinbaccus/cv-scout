namespace CVScout.Core;

/// <summary>One prepared application, as the user saw it.</summary>
public sealed record ShownDraft(long Job, int Version)
{
    public ShownDraft(Draft draft) : this(draft.JobId, draft.Version) { }
}

/// <summary>Applications before they're sent. Agents prepare and send them. Only the user approves them, in the app's window.</summary>
public sealed partial class Store
{
    private const string DraftSql = $"""
        SELECT d.*, j.company, j.title, j.location, j.workplace, j.pay_min, j.pay_max, j.url, j.closed_at, j.fit, r.file AS resume,
          {JobSql.Progress} AS progress, {JobSql.Attention} AS attention
        {JobSql.FromDrafts}
        """;

    /// <summary>Every application that's written but not sent. One that may have been sent stays until the user has checked.</summary>
    public Items<Draft> Drafts() => Database.Read(Drafts);

    public Items<Draft> Drafts(Db db) => db.All(
        $"""
        {DraftSql}
        WHERE a.id IS NULL AND ((j.status = 'accepted' AND j.closed_at IS NULL) OR d.state IN ('sending', 'unknown'))
        ORDER BY {JobSql.BestFirst}
        """, Core.Draft.From, Moments);

    public Draft Draft(long job) => Database.Read(db => Draft(db, job));

    private Draft Draft(Db db, long job) => FindDraft(db, job) ?? throw new Problem("No application has been prepared for this job");

    private Draft? FindDraft(Db db, long job) => db.First($"{DraftSql} WHERE j.id = $id", Core.Draft.From, [.. Moments, ("id", job)]);

    private static string Same(string question) => question.ToLowerInvariant().Words();

    private static string DraftState(Items<MissingAnswer> missing, string? blocker) =>
        (missing.Count == 0 && blocker is null ? Core.DraftState.Ready : Core.DraftState.NeedsUser).Name();

    /// <summary>Put new answers over the old ones. What the user wrote is never replaced or asked again.</summary>
    private static (Items<FormAnswer> Answers, Items<MissingAnswer> Missing) Combine(
        IEnumerable<FormAnswer> old, IEnumerable<FormAnswer> answers, IEnumerable<MissingAnswer> missing)
    {
        var kept = new OrderedDictionary<string, FormAnswer>();
        foreach (var answer in old.Where(answer => answer.Source == AnswerSource.User)) kept[Same(answer.Question)] = answer;
        var merged = answers.Select(answer => kept.Remove(Same(answer.Question), out var mine) ? mine : answer).ToList();
        merged.AddRange(kept.Values);
        var answered = merged.Where(answer => answer.Source == AnswerSource.User).Select(answer => Same(answer.Question)).ToHashSet();
        return (merged.ToItems(), missing.Where(question => !answered.Contains(Same(question.Question))).ToItems());
    }

    /// <summary>Keep a prepared application. With nothing missing and no blocker, it waits for the user's approval.</summary>
    /// <param name="blockerKind">Without it, the text of the blocker decides.</param>
    public async Task<Draft> SaveDraft(
        long job, string formUrl, IReadOnlyCollection<FormAnswer> answers, IReadOnlyCollection<MissingAnswer>? missing = null,
        string? blocker = null, Attention? blockerKind = null, string? note = null)
    {
        void CheckReady(Db db)
        {
            var problem = OpenJob(db, job).Progress switch
            {
                JobProgress.NeedsResume or JobProgress.MakingResume or JobProgress.ResumeProblem => "Make this job's resume first",
                JobProgress.ToScreen => "This job's resume has to be screened first",
                JobProgress.NeedsRewrite or JobProgress.DecideResume => "This job's resume didn't pass the screening",
                _ => null,
            };
            if (problem is not null) throw new Problem(problem);
        }
        Database.Read(db => { CheckReady(db); return true; });
        formUrl = WebAddress.Clean(formUrl);
        (missing, blocker) = (missing ?? [], blocker?.OrNull());
        if (blockerKind is not null && blocker is null) throw new Problem("Say in blocker what is in the way");
        if (answers.Count == 0 && missing.Count == 0 && blocker is null)
            throw new Problem("Give the form's answers, or say what is missing or in the way");
        var hidden = await links.HiddenRepositories(string.Join('\n', answers.Select(answer => answer.Answer))).ConfigureAwait(false);
        if (hidden.Count > 0)
            throw new Problem($"An employer can't open {string.Join(", ", hidden)}: private, gone, or GitHub couldn't be asked. Mention the project"
                + " by name if it helps, without its link");
        return Database.Write(db =>
        {
            // Again, because asking GitHub takes time.
            CheckReady(db);
            var (combined, left) = Combine(FindDraft(db, job)?.Answers ?? [], answers, missing);
            db.Run(
                """
                INSERT INTO drafts (job_id, form_url, answers, missing, blocker, blocker_kind, note, state, updated_at)
                  VALUES ($job, $url, $answers, $missing, $blocker, $kind, $note, $state, $now)
                  ON CONFLICT (job_id) DO UPDATE SET form_url = excluded.form_url, answers = excluded.answers,
                  missing = excluded.missing, blocker = excluded.blocker, blocker_kind = excluded.blocker_kind, note = excluded.note,
                  state = excluded.state, version = version + 1, approved_at = NULL, started_at = NULL, updated_at = excluded.updated_at
                """,
                ("job", job), ("url", formUrl), ("answers", Json.Write(combined)), ("missing", Json.Write(left)), ("blocker", blocker),
                ("kind", blockerKind?.Name()), ("note", note?.OrNull()), ("state", DraftState(left, blocker)), ("now", Now));
            db.Run(Schema.SortBlockers);
            return Draft(db, job);
        });
    }

    /// <summary>A draft that the user is changing, if it's still what they were shown.</summary>
    private Draft Shown(Db db, ShownDraft shown, params ReadOnlySpan<DraftState> states)
    {
        var draft = Draft(db, shown.Job);
        if (draft.Version != shown.Version || !states.Contains(draft.State))
            throw new Problem($"The application to {draft.Company} has changed. Look at it again first");
        return draft;
    }

    /// <summary>The user answers questions, or corrects answers. Optional questions they leave empty are skipped.</summary>
    public Draft AnswerDraft(ShownDraft shown, IReadOnlyDictionary<string, string> answers)
    {
        var given = new Dictionary<string, string>();
        foreach (var (question, answer) in answers) given[Same(question)] = answer.Trim();
        return Database.Write(db =>
        {
            OpenJob(db, shown.Job);
            var draft = Shown(db, shown, Core.DraftState.NeedsUser, Core.DraftState.Ready, Core.DraftState.Approved);
            var added = new List<FormAnswer>();
            FormAnswer Add(string question, string answer)
            {
                added.Add(new(question, answer, AnswerSource.User));
                return added[^1];
            }
            var all = draft.Answers.Select(item =>
                given.GetValueOrDefault(Same(item.Question)) is { Length: > 0 } text && text != item.Answer ? Add(item.Question, text) : item).ToList();
            var missing = new List<MissingAnswer>();
            foreach (var item in draft.Missing)
            {
                var text = given.GetValueOrDefault(Same(item.Question));
                if (!string.IsNullOrEmpty(text)) all.Add(Add(item.Question, text));
                else if (item.Required || text is null) missing.Add(item);
            }
            foreach (var item in added)
                db.Run("INSERT INTO saved_answers (job_id, question, answer, at) VALUES ($job, $question, $answer, $now)",
                    ("job", shown.Job), ("question", item.Question), ("answer", item.Answer), ("now", Now));
            db.Run(
                """
                UPDATE drafts SET answers = $answers, missing = $missing, state = $state, version = version + 1, approved_at = NULL,
                  updated_at = $now WHERE job_id = $job
                """,
                ("answers", Json.Write(all)), ("missing", Json.Write(missing)), ("state", DraftState(missing.ToItems(), draft.Blocker)),
                ("now", Now), ("job", shown.Job));
            return Draft(db, shown.Job);
        });
    }

    // Approving

    /// <summary>The user approves a batch. All of it, or none.</summary>
    public void Approve(IReadOnlyCollection<ShownDraft> batch) => Database.Write(db =>
    {
        foreach (var item in batch)
        {
            var draft = Shown(db, item, Core.DraftState.Ready);
            if (draft.Progress != JobProgress.ToApprove || draft.ClosedAt is not null)
                throw new Problem($"The application to {draft.Company} can't be sent any more. Look at it again first");
            db.Run("UPDATE drafts SET state = 'approved', approved_at = $now WHERE job_id = $job", ("now", Now), ("job", item.Job));
        }
    });

    public Draft TakeBackApproval(long job) => Database.Write(db =>
    {
        var changed = db.Run(
            "UPDATE drafts SET state = 'ready', approved_at = NULL, version = version + 1 WHERE job_id = $job AND state = 'approved'", ("job", job));
        return changed > 0 ? Draft(db, job) : throw new Problem("Too late: this application isn't waiting to be sent any more");
    });

    /// <summary>Forget a prepared application, so an agent prepares it again.</summary>
    public void DiscardDraft(long job) => Database.Write(db =>
    {
        if (db.Run("DELETE FROM drafts WHERE job_id = $job AND state IN ('needs_user', 'ready', 'approved')", ("job", job)) == 0)
            throw new Problem("There is no unsent application to prepare again");
    });

    // Sending

    /// <summary>Hand out an approved application to be sent, once. This is the only way to get one.</summary>
    public Draft StartSubmission(long job) => Database.Write(db =>
    {
        if (OpenJob(db, job).Progress != JobProgress.Approved) throw new Problem("The user hasn't approved this application. Don't send it");
        db.Run("UPDATE drafts SET state = 'sending', started_at = $now, note = NULL WHERE job_id = $job", ("now", Now), ("job", job));
        return Draft(db, job);
    });

    /// <summary>What came of sending it. Only Sent makes it an application, and Unknown is never tried again by itself.</summary>
    /// <param name="blockerKind">Without it, the note decides if it was blocked.</param>
    public Draft FinishSubmission(
        long job, SubmissionResult result, string note, IReadOnlyCollection<MissingAnswer>? missing = null, bool blocked = false,
        Attention? blockerKind = null)
    {
        blocked |= blockerKind is not null;
        var said = note.OrNull() ?? throw new Problem("Say what the site showed");
        if (result != SubmissionResult.NotSent && (missing is { Count: > 0 } || blocked))
            throw new Problem("Only an application that wasn't sent can have missing answers or a blocker");
        return Database.Write(db =>
        {
            var draft = Draft(db, job);
            if (draft.State != Core.DraftState.Sending) throw new Problem("This application isn't being sent. Call start_submission first");
            // The user may have pressed "I applied" in the meantime. Then it's already recorded.
            if (result == SubmissionResult.Sent && Job(db, job).ApplicationId is null) AddApplication(db, job, $"Sent by an agent. {said}");
            var (answers, left) = Combine(draft.Answers, draft.Answers, missing ?? []);
            var blocker = blocked ? said : null;
            db.Run(
                """
                UPDATE drafts SET state = $state, note = $note, answers = $answers, missing = $missing, blocker = $blocker, blocker_kind = $kind,
                  version = version + 1, updated_at = $now WHERE job_id = $job
                """,
                ("state", result == SubmissionResult.NotSent ? DraftState(left, blocker) : result.Name()), ("note", said),
                ("answers", Json.Write(answers)), ("missing", Json.Write(left)), ("blocker", blocker),
                ("kind", blockerKind?.Name()), ("now", Now), ("job", job));
            db.Run(Schema.SortBlockers);
            return Draft(db, job);
        });
    }

    /// <summary>The user checked whether an application of unknown fate was sent.</summary>
    public void SettleSubmission(long job, bool sent) => Database.Write(db =>
    {
        var draft = Draft(db, job);
        if (draft.Progress != JobProgress.CheckSent) throw new Problem("There is nothing to check for this application");
        if (sent) AddApplication(db, job, draft.Note ?? "");
        db.Run("UPDATE drafts SET state = $state, version = version + 1, updated_at = $now WHERE job_id = $job",
            ("state", sent ? "sent" : "ready"), ("now", Now), ("job", job));
    });

    // Saved answers

    /// <summary>What the user answered on earlier forms, newest first.</summary>
    public Items<SavedAnswer> SavedAnswers(int limit = 500) => Database.Read(db => SavedAnswers(db, limit));

    private static Items<SavedAnswer> SavedAnswers(Db db, int? limit) => db.All(
        """
        SELECT s.question, s.answer, coalesce(j.company, s.company) AS company, s.at
        FROM saved_answers s LEFT JOIN jobs j ON j.id = s.job_id ORDER BY s.at DESC, s.id DESC LIMIT $limit
        """, row => new SavedAnswer(row.Text("question"), row.Text("answer"), row.Time("at"), row.TextOrNull("company")), ("limit", limit ?? -1));

    /// <summary>Add answers from an exported profile, given newest first. Those that are here already are skipped.</summary>
    private static void AddSavedAnswers(Db db, IEnumerable<SavedAnswer> answers)
    {
        foreach (var answer in answers.Reverse())
            db.Run(
                """
                INSERT INTO saved_answers (question, answer, company, at) SELECT $question, $answer, $company, $at
                 WHERE NOT EXISTS (SELECT 1 FROM saved_answers s LEFT JOIN jobs j ON j.id = s.job_id
                   WHERE s.question = $question AND s.answer = $answer AND coalesce(j.company, s.company) IS $company)
                """, ("question", answer.Question), ("answer", answer.Answer), ("company", answer.Company), ("at", answer.At));
    }
}
