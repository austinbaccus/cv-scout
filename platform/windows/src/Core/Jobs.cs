namespace CVScout.Core;

/// <summary>Pieces of SQL that several queries about jobs share. They need the values of Store.Moments.</summary>
internal static class JobSql
{
    /// <summary>A run that stopped halfway can't say whether it sent the application, so after 30 minutes the user has to check.</summary>
    public const string Progress = $"""
        CASE
          WHEN a.id IS NOT NULL THEN 'applied'
          WHEN d.state = 'unknown' OR (d.state = 'sending' AND d.started_at < $lost) THEN 'check_sent'
          WHEN d.state = 'sending' THEN 'sending'
          WHEN j.status = 'rejected' THEN NULL
          WHEN r.state = 'waiting' THEN 'making_resume'
          WHEN r.state = 'failed' THEN 'resume_problem'
          WHEN r.state IS NOT 'ready' THEN 'needs_resume'
          WHEN d.state = 'approved' THEN 'approved'
          WHEN d.state = 'ready' THEN 'to_approve'
          WHEN d.state = 'needs_user' THEN 'needs_you'
          WHEN c.id IS NULL THEN 'to_screen'
          WHEN c.verdict = 'interview' OR c.overruled_at IS NOT NULL THEN 'resume_ready'
          WHEN c.verdict = 'improve' AND {TimesToImprove} <= {Rewrites} THEN 'needs_rewrite'
          ELSE 'decide_resume' END
        """;

    /// <summary>What the user has to do. Answering the questions isn't enough while there is a blocker, so that goes first.</summary>
    public const string Attention = $"""
        CASE {Progress} WHEN 'check_sent' THEN 'check_sent'
          WHEN 'needs_you' THEN CASE WHEN d.blocker IS NULL THEN 'questions' ELSE coalesce(d.blocker_kind, 'other') END END
        """;

    private const string TimesToImprove = """
        (SELECT count(*) FROM resume_screenings oc JOIN resumes o ON o.id = oc.resume_id WHERE o.job_id = j.id AND oc.verdict = 'improve')
        """;

    /// <summary>Store.Rewrites, as text.</summary>
    private const string Rewrites = "2";

    /// <summary>
    /// The circle that a job is in. Until it has a resume, the job stays where its fit puts it. A fit of 2 still
    /// counts as bad: see docs/job-fit.md.
    /// </summary>
    public const string Stage = $"""
        CASE
          WHEN a.outcome IN ('offer', 'no_offer', 'no_interview', 'withdrawn') THEN a.outcome
          WHEN a.outcome = 'interviewing' OR a.stage <> 'applied' THEN 'interview'
          WHEN a.id IS NOT NULL THEN 'applied'
          WHEN j.status = 'rejected' THEN 'not_interested'
          WHEN {Progress} = 'check_sent' THEN 'needs_attention'
          WHEN j.closed_at IS NOT NULL THEN 'not_interested'
          WHEN {Progress} = 'needs_you' THEN 'needs_attention'
          WHEN {Progress} = 'to_approve' THEN 'to_approve'
          WHEN {Progress} IN ('approved', 'sending') THEN 'approved'
          WHEN {Progress} = 'resume_ready' THEN 'screened'
          WHEN {Progress} IN ('making_resume', 'to_screen') THEN 'resume_made'
          WHEN {Progress} IN ('resume_problem', 'needs_rewrite', 'decide_resume') OR (j.status = 'accepted' AND r.state = 'sent_back')
            THEN 'resume_needs_work'
          WHEN j.fit = 0 THEN 'found'
          WHEN j.fit <= 2 THEN 'bad_fit'
          ELSE 'rated' END
        """;

    public const string Columns = $"""
        j.id, j.source_id, s.name AS source_name, j.url, j.apply_url, j.company, j.title, j.location, j.workplace,
        j.pay_min, j.pay_max, j.preferred, j.status, j.decided_by, j.rank, j.reason, j.posted_at, j.found_at, j.closed_at,
        j.fit, j.fit_reason, j.fit_by, a.id AS application_id, a.resume AS sent_resume, {Progress} AS progress, {Attention} AS attention
        """;

    public const string From = $"FROM jobs j LEFT JOIN drafts d ON d.job_id = j.id {OtherTables}";

    public const string FromDrafts = $"FROM drafts d JOIN jobs j ON j.id = d.job_id {OtherTables}";

    private const string OtherTables = """
        LEFT JOIN sources s ON s.id = j.source_id LEFT JOIN applications a ON a.job_id = j.id
        LEFT JOIN resumes r ON r.id = (SELECT max(id) FROM resumes WHERE job_id = j.id)
        LEFT JOIN resume_screenings c ON c.resume_id = r.id
        """;

    /// <summary>The finder's score, and a bonus for a place the user prefers and for being new.</summary>
    private const string Score = """
        (j.score + CASE WHEN j.preferred THEN 2 ELSE 0 END
          + CASE WHEN j.posted_at > $week THEN 2 WHEN j.posted_at > $month THEN 1 ELSE 0 END)
        """;
    public const string BestFirst = $"j.rank NULLS LAST, {Score} DESC, j.posted_at DESC NULLS LAST, j.id DESC";

    /// <summary>
    /// Employers cap how many applications they take from one person, and a few post hundreds of jobs. So only this many jobs of a company
    /// are in play at a time. The rest are held, and move up by themselves when one is rejected or a month has passed.
    /// </summary>
    private const string PerCompany = "12";
    private const string ToReview = "j.status = 'new' AND j.closed_at IS NULL AND a.id IS NULL";
    public const string InTurn = $"""
        j.id IN (
          SELECT t.id FROM (
            SELECT j.id, j.company_key, row_number() OVER (PARTITION BY j.company_key ORDER BY {BestFirst}) AS place
              FROM jobs j LEFT JOIN applications a ON a.job_id = j.id WHERE {ToReview}
          ) t LEFT JOIN (
            SELECT o.company_key, count(*) AS n FROM jobs o LEFT JOIN applications oa ON oa.job_id = o.id
             WHERE oa.applied_at > $month OR (oa.id IS NULL AND o.status = 'accepted' AND o.closed_at IS NULL)
             GROUP BY 1
          ) busy ON busy.company_key = t.company_key WHERE t.place + coalesce(busy.n, 0) <= {PerCompany})
        """;

    /// <summary>
    /// The jobs that agents write resumes for by themselves: what was started, what the user picked, and what isn't a bad fit. A company's
    /// jobs that nobody has rated wait for their turn, or one that posts hundreds would get hundreds of resumes.
    /// </summary>
    public const string NeedsResume = $"""
        {Progress} IN ('resume_problem', 'needs_rewrite') OR ({Progress} = 'needs_resume' AND (r.id IS NOT NULL OR {UserPicked}
          OR j.fit > 2 OR (j.fit = 0 AND (j.status = 'accepted' OR {InTurn}))))
        """;
    private const string UserPicked = "(j.status = 'accepted' AND j.decided_by IS 'user')";

    /// <summary>The order that agents work in: what was started, what the user picked, and then the best fit. Jobs without a rating come last.</summary>
    public const string WorkOrder = $"r.id IS NULL, {UserPicked} DESC, j.fit DESC, j.status = 'accepted' DESC, {BestFirst}";

    public static string List(JobList list) => list switch
    {
        JobList.New => $"{ToReview} AND {InTurn}",
        JobList.Held => $"{ToReview} AND NOT {InTurn}",
        JobList.Accepted => "j.status = 'accepted' AND j.closed_at IS NULL AND a.id IS NULL",
        JobList.Rejected => "j.status = 'rejected'",
        _ => "1",
    };

    public const string IsRemote = "is_remote(j.workplace, j.location)";

    /// <summary>Those that need the same from the user come together.</summary>
    private static readonly string progressOrder = $"{Place<JobProgress>(Progress)} * 10 + coalesce({Place<Attention>(Attention)}, 0)";

    private static string Place<T>(string value) where T : struct, Enum =>
        $"CASE {value} {string.Join(' ', Wire.All<T>().Select((name, place) => $"WHEN '{name}' THEN {place}"))} END";

    /// <summary>Jobs that don't state something come last both ways. Pay goes up from the bottom of the range, and down from the top.</summary>
    public static string Order(JobSort sort, bool descending)
    {
        var column = sort switch
        {
            JobSort.Title => "fold(j.title)",
            JobSort.Company => "j.company_key",
            JobSort.Location => "fold(j.location)",
            JobSort.Workplace => $"CASE WHEN {IsRemote} THEN 'remote' ELSE j.workplace END",
            JobSort.Pay => descending ? "coalesce(j.pay_max, j.pay_min)" : "coalesce(j.pay_min, j.pay_max)",
            JobSort.Posted => "j.posted_at",
            JobSort.Fit => "j.fit",
            JobSort.Progress => progressOrder,
            _ => null,
        };
        return column is null ? BestFirst : $"{column} {(descending ? "DESC" : "ASC")} NULLS LAST, {BestFirst}";
    }
}

public sealed partial class Store
{
    /// <summary>The times that the queries about jobs compare with.</summary>
    private (string, object?)[] Moments
    {
        get
        {
            var now = Now;
            return [("now", now), ("week", now - 7 * Day), ("month", now - 30 * Day), ("lost", now - TimeSpan.FromMinutes(30))];
        }
    }

    public JobPage Jobs(JobQuery query) => Database.Read(db => Jobs(db, query));

    public JobPage Jobs(Db db, JobQuery query)
    {
        var filters = new List<string> { JobSql.List(query.List) };
        var values = Moments.ToList();
        if (query.Remote is { } remote) filters.Add($"{(remote ? "" : "NOT ")}{JobSql.IsRemote}");
        void Filter(string filter, string name, object? value)
        {
            if (value is null) return;
            filters.Add(filter);
            values.Add((name, value));
        }
        Filter("j.fit >= $min_fit", "min_fit", query.MinFit);
        Filter("j.fit <= $max_fit", "max_fit", query.MaxFit);
        Filter($"{JobSql.Progress} = $progress", "progress", query.Progress?.Name());
        Filter($"{JobSql.Stage} = $stage", "stage", query.Stage?.Name());
        Filter($"{JobSql.Attention} = $attention", "attention", query.Attention?.Name());
        foreach (var (i, word) in query.Search.ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Index())
            Filter($"instr(fold(concat_ws(' ', j.company, j.title, j.location)), $word{i}) > 0", $"word{i}", word);

        var whole = $"{JobSql.From} WHERE {string.Join(" AND ", filters)}";
        var total = (int)db.Number($"SELECT count(*) {whole}", [.. values]);
        var offset = Math.Max(0, query.Offset);
        var items = db.All(
            $"SELECT {JobSql.Columns} {whole} ORDER BY {JobSql.Order(query.Sort, query.Descending)} LIMIT $limit OFFSET $offset",
            Core.Job.From, [.. values, ("limit", Math.Clamp(query.Limit, 1, 200)), ("offset", offset)]);
        return new(total, offset, items);
    }

    public StageCounts JobsPerStage() => Database.Read(JobsPerStage);

    public StageCounts JobsPerStage(Db db)
    {
        var counts = db.All($"SELECT {JobSql.Stage} AS stage, count(*) AS n {JobSql.From} GROUP BY 1",
            row => (Stage: row.Choice<JobStage>("stage"), Count: row.Number("n")), Moments).ToDictionary(row => row.Stage, row => row.Count);
        return new(Enum.GetValues<JobStage>().Select(stage => counts.GetValueOrDefault(stage)).ToItems());
    }

    public Job Job(long id) => Database.Read(db => Job(db, id));

    public Job Job(Db db, long id) =>
        db.First($"SELECT {JobSql.Columns}, j.description {JobSql.From} WHERE j.id = $id",
            row => Core.Job.From(row) with { Description = row.TextOrNull("description") }, [.. Moments, ("id", id)])
        ?? throw new Problem("No such job");

    /// <summary>Which of these postings are already saved.</summary>
    public Items<string> KnownUrls(IEnumerable<string> urls)
    {
        var cleaned = urls.Select(url => (Given: url, Clean: WebAddress.CleanOrNull(url))).Where(url => url.Clean is not null).ToList();
        var known = Database.Read(db => db.All("SELECT url FROM jobs WHERE url IN (SELECT value FROM json_each($urls))",
            row => row.Text("url"), ("urls", Json.Write(cleaned.Select(url => url.Clean))))).ToHashSet();
        return cleaned.Where(url => known.Contains(url.Clean!)).Select(url => url.Given).ToItems();
    }

    /// <summary>The postings already saved from a source, so the finder doesn't have to open them again.</summary>
    public Items<SavedPosting> SavedPostings(long source, DataId? from = null) => Database.Read(db =>
    {
        Check(from);
        return db.All("SELECT url, status, closed_at IS NULL AS open FROM jobs WHERE source_id = $source",
            row => new SavedPosting(row.Text("url"), row.Choice<JobStatus>("status"), row.Flag("open")), ("source", source));
    });

    // Saving postings

    /// <summary>Add or refresh postings.</summary>
    /// <param name="complete">This is everything the source lists, so a job that's missing has closed.</param>
    /// <param name="stillOpen">Saved postings that are still listed but weren't opened again. They stay as they are.</param>
    /// <param name="listed">How many postings the site has in all.</param>
    public SaveCounts SavePostings(
        IEnumerable<Posting> postings, long? source = null, bool complete = false, IReadOnlyCollection<string>? stillOpen = null,
        int? listed = null, DataId? from = null) => Database.Write(db =>
        {
            Check(from);
            return SavePostings(db, postings, source, complete, stillOpen ?? [], listed);
        });

    private SaveCounts SavePostings(
        Db db, IEnumerable<Posting> given, long? sourceId, bool complete = false, IReadOnlyCollection<string>? stillOpen = null, int? listed = null)
    {
        var (added, toReview, updated, duplicates, closed, invalid) = (0, 0, 0, 0, 0, 0);
        var source = sourceId is null ? null : Source(db, sourceId.Value);
        // By address, in the order they came. The last one with an address counts.
        var found = new OrderedDictionary<string, Posting>();
        foreach (var posting in given)
        {
            var url = WebAddress.CleanOrNull(posting.Url);
            var applyUrl = posting.ApplyUrl is null ? null : WebAddress.CleanOrNull(posting.ApplyUrl);
            if (url is null || (posting.ApplyUrl is not null && applyUrl is null) || posting.Title == "") invalid++;
            else found[url] = posting with { Url = url, ApplyUrl = applyUrl };
        }

        var old = db.All("SELECT id, url, status, decided_by FROM jobs WHERE url IN (SELECT value FROM json_each($urls))",
            row => (Id: row.Id("id"), Url: row.Text("url"), Status: row.Choice<JobStatus>("status"), DecidedBy: row.ChoiceOrNull<Decider>("decided_by")),
            ("urls", Json.Write(found.Keys))).ToDictionary(job => job.Url);
        var postings = found.Values.Where(posting => old.ContainsKey(posting.Url) || IsWorthKeeping(posting, source))
            .Select(posting =>
            {
                var company = (posting.Company?.OrNull() ?? source?.Name ?? WebAddress.Name(posting.Url)).Trim();
                return (Posting: posting, Company: company, Print: Fingerprint.Of(company, posting.Title, posting.Location));
            }).ToList();
        // The same job under another address, still open or already applied to.
        var taken = db.All(
            """
            SELECT j.fingerprint FROM jobs j LEFT JOIN applications a ON a.job_id = j.id
             WHERE j.fingerprint IN (SELECT value FROM json_each($prints)) AND (j.closed_at IS NULL OR a.id IS NOT NULL)
            """, row => row.Text("fingerprint"), ("prints", Json.Write(postings.Select(posting => posting.Print)))).ToHashSet();

        var now = Now;
        foreach (var (posting, company, print) in postings)
        {
            var isKnown = old.TryGetValue(posting.Url, out var job);
            if (!isKnown && taken.Contains(print))
            {
                duplicates++;
                continue;
            }
            // Clear mismatches are kept to explain the filter, but their text isn't worth the space.
            var isTextWanted = posting.Rejection is null || (isKnown && job.DecidedBy != Decider.Filter);
            (string, object?)[] values =
            [
                ("source_id", sourceId), ("url", posting.Url), ("apply_url", posting.ApplyUrl), ("company", company),
                ("company_key", company.ToLowerInvariant()), ("title", posting.Title), ("location", posting.Location),
                ("workplace", posting.Workplace?.Name()), ("pay_min", posting.PayMin), ("pay_max", posting.PayMax),
                ("description", isTextWanted ? posting.Description : null), ("fingerprint", print), ("preferred", posting.Preferred),
                ("score", posting.Score), ("status", posting.Rejection is null ? "new" : "rejected"),
                ("decided_by", posting.Rejection is null ? null : "filter"), ("reason", posting.Rejection), ("posted_at", posting.PostedAt),
                ("now", now),
            ];
            if (isKnown)
            {
                updated++;
                // A new reading only changes the filter's own decisions, never an agent's or the user's.
                var verdict = job.Status == JobStatus.New || job.DecidedBy == Decider.Filter
                    ? ", status = $status, decided_by = $decided_by, reason = $reason" : "";
                db.Run(
                    $"""
                    UPDATE jobs SET source_id = coalesce($source_id, source_id), apply_url = coalesce($apply_url, apply_url),
                      company = $company, company_key = $company_key, title = $title, location = coalesce($location, location),
                      workplace = coalesce($workplace, workplace), pay_min = coalesce($pay_min, pay_min),
                      pay_max = coalesce($pay_max, pay_max), description = coalesce($description, description),
                      fingerprint = $fingerprint, preferred = $preferred, score = $score, posted_at = coalesce($posted_at, posted_at),
                      last_seen_at = $now, closed_at = NULL{verdict} WHERE id = $id
                    """, [.. values, ("id", job.Id)]);
            }
            else
            {
                taken.Add(print);
                added++;
                if (posting.Rejection is null) toReview++;
                db.Run(
                    """
                    INSERT INTO jobs (source_id, url, apply_url, company, company_key, title, location, workplace, pay_min, pay_max,
                      description, fingerprint, preferred, score, status, decided_by, reason, posted_at, found_at, last_seen_at)
                    VALUES ($source_id, $url, $apply_url, $company, $company_key, $title, $location, $workplace, $pay_min, $pay_max,
                      $description, $fingerprint, $preferred, $score, $status, $decided_by, $reason, $posted_at, $now, $now)
                    """, values);
            }
        }

        if (stillOpen is { Count: > 0 })
            db.Run("UPDATE jobs SET last_seen_at = $now, closed_at = NULL WHERE url IN (SELECT value FROM json_each($urls)) AND source_id IS $source",
                ("now", now), ("urls", Json.Write(stillOpen)), ("source", sourceId));
        if (sourceId is not null && listed is not null)
            db.Run("UPDATE sources SET listed = $listed WHERE id = $source", ("listed", listed), ("source", sourceId));
        if (sourceId is not null && complete)
            closed = db.Run(
                """
                UPDATE jobs SET closed_at = $now WHERE source_id = $source AND closed_at IS NULL
                   AND url NOT IN (SELECT value FROM json_each($urls))
                """,
                ("now", now), ("source", sourceId), ("urls", Json.Write(postings.Select(posting => posting.Posting.Url).Concat(stillOpen ?? []))));
        return new(added, toReview, updated, duplicates, closed, invalid, found.Count - postings.Count);
    }

    /// <summary>
    /// Clear mismatches and old postings of imported sites aren't kept, because they would add hundreds of thousands of rows. A mismatch
    /// that comes with its text was only found by opening the posting. It's kept, so that it isn't opened again.
    /// </summary>
    private bool IsWorthKeeping(Posting posting, Source? source)
    {
        if (source is not { Imported: true }) return true;
        if (posting.Rejection is not null) return posting.Description is not null;
        return posting.PostedAt is not { } posted || posted >= Now - 30 * Day;
    }

    /// <summary>Add a job by hand. It counts as accepted, because the user chose it.</summary>
    public Job AddJob(string url, string title, string company, string? location = null)
    {
        url = WebAddress.Clean(url);
        if (title.OrNull() is not { } name || company.OrNull() is not { } employer) throw new Problem("A job needs a title and a company");
        return Database.Write(db =>
        {
            if (db.IsTrue("SELECT EXISTS (SELECT 1 FROM jobs WHERE url = $url)", ("url", url))) throw new Problem("That job is already saved");
            if (SavePostings(db, [new(url, name) { Company = employer, Location = location?.OrNull() }], null).Duplicates > 0)
                throw new Problem("The same job is already saved under another address");
            return Judge(db, db.Number("SELECT id FROM jobs WHERE url = $url", ("url", url)), true, Decider.User, "Added by hand");
        });
    }

    // Deciding

    /// <summary>How likely the user is to get the job, from 1 (a long shot) to 5 (easy to get).</summary>
    public Job Rate(long id, int fit, Decider by, string? reason = null)
    {
        if (fit is < 1 or > 5) throw new Problem("fit must be a whole number from 1 to 5");
        return Database.Write(db =>
        {
            if (Job(db, id).FitBy == Decider.User && by == Decider.Agent) throw new Problem("The user already rated this job");
            db.Run("UPDATE jobs SET fit = $fit, fit_by = $by, fit_reason = $reason WHERE id = $id",
                ("fit", fit), ("by", by.Name()), ("reason", reason), ("id", id));
            return Job(db, id);
        });
    }

    public Job Judge(long id, bool accept, Decider by, string? reason = null, int? rank = null) =>
        Database.Write(db => Judge(db, id, accept, by, reason, rank));

    private Job Judge(Db db, long id, bool accept, Decider by, string? reason, int? rank = null)
    {
        if (rank is < 1 or > 4) throw new Problem("rank must be 1, 2, 3 or 4");
        var job = Job(db, id);
        if (by == Decider.Agent && job.DecidedBy == Decider.User) throw new Problem("The user already decided on this job");
        db.Run("UPDATE jobs SET status = $status, decided_by = $by, reason = $reason, rank = $rank WHERE id = $id",
            ("status", accept ? "accepted" : "rejected"), ("by", by.Name()), ("reason", reason), ("rank", accept ? rank ?? job.Rank : null), ("id", id));
        return Job(db, id);
    }
}
