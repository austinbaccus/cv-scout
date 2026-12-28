using Microsoft.Data.Sqlite;

namespace CVScout.Core;

/// <summary>What to change about a source. Whatever is null stays as it is.</summary>
public sealed record SourceChanges
{
    public string? Name { get; init; }
    public string? Url { get; init; }
    public bool? Enabled { get; init; }

    /// <summary>An empty text takes the industry away.</summary>
    public string? Industry { get; init; }
    public SourceKind? Kind { get; init; }

    /// <summary>Agent to always have an agent browse it, or Detect to let the finder look for a feed again.</summary>
    public SourceReader? Reader { get; init; }
}

public sealed partial class Store
{
    private const string SourceSql = """
        SELECT s.*, (SELECT count(*) FROM jobs j WHERE j.source_id = s.id AND j.closed_at IS NULL AND j.status <> 'rejected') AS open_jobs
        FROM sources s
        """;

    /// <summary>Sites the finder found by itself are read this many times less often than the ones the user chose.</summary>
    private const int ImportedInterval = 4;
    private static readonly TimeSpan candidateInterval = TimeSpan.FromDays(30);

    public Items<Source> Sources() => Database.Read(Sources);

    public Items<Source> Sources(Db db) => db.All($"{SourceSql} ORDER BY fold(s.name), s.id", Core.Source.From);

    /// <summary>For agents, because the whole list can be thousands of sites.</summary>
    public (int Total, Items<Source> Items) SearchSources(string query = "", int limit = 100)
    {
        var word = query.Trim().ToLowerInvariant();
        var found = Sources().Where(source => $"{source.Name} {source.Url} {source.Industry}".ToLowerInvariant().Contains(word)).ToList();
        return (found.Count, found.Take(Math.Clamp(limit, 1, 500)).ToItems());
    }

    public Source Source(long id) => Database.Read(db => Source(db, id));

    private static Source Source(Db db, long id) =>
        db.First($"{SourceSql} WHERE s.id = $id", Core.Source.From, ("id", id)) ?? throw new Problem("No such source");

    /// <summary>
    /// Whether the user has said what jobs they want. Until then the finder gets no work, or it would fill the list with companies that
    /// suit somebody else.
    /// </summary>
    private static bool IsSetUp(Db db) => db.IsTrue("SELECT EXISTS (SELECT 1 FROM document_versions WHERE name = 'relevant-jobs')");

    /// <summary>
    /// Enabled sources that the finder or an agent should read now. Those are the ones never read before, the ones someone asked for, and,
    /// if <paramref name="interval"/> isn't 0, the ones last read longer ago than that. Imported sites wait longer. The finder also gets
    /// every site whose reader isn't known yet.
    /// </summary>
    public Handout<Source> DueSources(SourceReader reader, TimeSpan interval = default)
    {
        // Read first: if an import comes in between, the result is refused and the work is handed out again.
        var data = DataId;
        return new(data, Database.Read(db => DueSources(db, reader, interval)));
    }

    private Items<Source> DueSources(Db db, SourceReader reader, TimeSpan interval)
    {
        if (!IsSetUp(db)) return [];
        var readers = reader == SourceReader.Agent ? "'agent'" : "'detect', 'finder'";
        return db.All(
            $"""
            {SourceSql}
             WHERE s.enabled AND s.reader IN ({readers}) AND (s.reader = 'detect' OR s.check_requested OR s.last_checked_at IS NULL
               OR ($timer AND s.last_checked_at < CASE WHEN s.imported THEN $imported ELSE $chosen END))
             ORDER BY s.imported, s.last_checked_at NULLS FIRST, s.id
            """,
            Core.Source.From, ("timer", interval > TimeSpan.Zero), ("chosen", Now - interval), ("imported", Now - ImportedInterval * interval));
    }

    /// <summary><paramref name="kind"/> is worked out from the address if it's left out.</summary>
    public Source AddSource(string url, string? name = null, SourceKind? kind = null, string? industry = null)
    {
        url = WebAddress.Clean(url);
        return Database.Write(db =>
        {
            var added = db.Run(
                "INSERT INTO sources (name, url, kind, industry, created_at) VALUES ($name, $url, $kind, $industry, $now) ON CONFLICT (url) DO NOTHING",
                ("name", name?.OrNull() ?? WebAddress.Name(url)), ("url", url), ("kind", (kind ?? WebAddress.Kind(url)).Name()),
                ("industry", industry?.ToLowerInvariant().OrNull()), ("now", Now));
            return added > 0 ? Source(db, db.LastId) : throw new Problem("That site is already on the list");
        });
    }

    public Source ChangeSource(long id, SourceChanges changes) => Database.Write(db =>
    {
        var current = Source(db, id);
        var values = new List<(string Name, object? Value)>();
        if (changes.Name is not null) values.Add(("name", changes.Name.OrNull() ?? throw new Problem("A source needs a name")));
        if (changes.Enabled is not null) values.Add(("enabled", changes.Enabled));
        if (changes.Industry is not null) values.Add(("industry", changes.Industry.ToLowerInvariant().OrNull()));
        if (changes.Kind is { } kind) values.Add(("kind", kind.Name()));
        var url = changes.Url is null ? current.Url : WebAddress.Clean(changes.Url);
        if (url != current.Url) values.AddRange([("url", url), ("last_checked_at", null)]);
        if (changes.Reader is SourceReader.Agent or SourceReader.Detect || url != current.Url)
        {
            var reader = changes.Reader == SourceReader.Agent ? SourceReader.Agent : SourceReader.Detect;
            values.AddRange([("reader", reader.Name()), ("feed", null), ("board", null), ("last_error", null)]);
        }
        if (values.Count > 0)
        {
            try
            {
                // The column names are the ones above, never the caller's.
                db.Run($"UPDATE sources SET {string.Join(", ", values.Select(value => $"{value.Name} = ${value.Name}"))} WHERE id = $id",
                    [.. values, ("id", id)]);
            }
            catch (SqliteException error) when (error.SqliteExtendedErrorCode == SQLitePCL.raw.SQLITE_CONSTRAINT_UNIQUE)
            {
                throw new Problem("That site is already on the list");
            }
        }
        return Source(db, id);
    });

    /// <summary>Jobs already found stay, because applications point to them.</summary>
    public void RemoveSource(long id) => Database.Write(db =>
    {
        if (db.Run("DELETE FROM sources WHERE id = $id", ("id", id)) == 0) throw new Problem("No such source");
    });

    /// <summary>Ask for one source to be read, or all of them.</summary>
    public void RequestCheck(long? id = null) => Database.Write(db =>
    {
        if (RequestCheck(db, id) > 0 || id is null) return;
        Source(db, id.Value);
        throw new Problem("This source is paused. Turn it on first");
    });

    /// <summary>Ask for every source that this reader reads.</summary>
    public void RequestCheck(SourceReader reader) => Database.Write(db => RequestCheck(db, reader: reader));

    private static int RequestCheck(Db db, long? id = null, SourceReader? reader = null) => db.Run(
        "UPDATE sources SET check_requested = 1 WHERE enabled AND ($id IS NULL OR id = $id) AND ($reader IS NULL OR reader = $reader)",
        ("id", id), ("reader", reader?.Name()));

    public FinderProgress FinderProgress() => Database.Read(db => new FinderProgress(
        DueSources(db, SourceReader.Finder, TimeSpan.Zero).Count,
        db.First("SELECT max(last_checked_at) AS at FROM sources WHERE reader = 'finder'", row => row.TimeOrNull("at")),
        db.All(
            "SELECT name, last_error FROM sources WHERE enabled AND reader = 'finder' AND last_error IS NOT NULL ORDER BY name",
            row => new SourceTrouble(row.Text("name"), row.Text("last_error")))));

    /// <summary>The finder's answer to how a site is read: through a feed it knows, or by an agent.</summary>
    public Source SetReader(long id, string url, string? feed, string? board, DataId? from = null)
    {
        if (feed is null != board is null) throw new Problem("Give both feed and board, or neither");
        return Database.Write(db =>
        {
            Check(from);
            // The address may have been edited, or an agent chosen, while the finder was looking.
            var updated = db.Run(
                "UPDATE sources SET reader = $reader, feed = $feed, board = $board WHERE id = $id AND url = $url AND reader = 'detect'",
                ("reader", feed is null ? "agent" : "finder"), ("feed", feed), ("board", board), ("id", id), ("url", url));
            var source = Source(db, id);
            return updated > 0 ? source : throw new Problem("This source has changed since it was handed out");
        });
    }

    /// <summary><paramref name="gone"/> means the site no longer exists. One that the finder added by itself is then paused.</summary>
    public void FinishCheck(long id, string? error = null, bool gone = false, DataId? from = null) => Database.Write(db =>
    {
        Check(from);
        var changed = db.Run(
            """
            UPDATE sources SET last_checked_at = $now, check_requested = 0, last_error = $error, enabled = enabled AND NOT (imported AND $gone)
             WHERE id = $id
            """, ("now", Now), ("error", error), ("gone", gone), ("id", id));
        if (changed == 0) throw new Problem("No such source");
    });

    // Candidates: company boards that could become sources

    /// <summary>
    /// Remember boards the finder knows of. Ones already known are left as they are, but can gain a name or an industry. Returns how many
    /// are new. <paramref name="searched"/> is true for the last batch of a search of the web, so the next one waits a month.
    /// </summary>
    public int AddCandidates(IEnumerable<FoundBoard> boards, bool searched = false) => Database.Write(db =>
    {
        var before = db.Number("SELECT count(*) FROM candidates");
        using var save = db.Command(
            """
            INSERT INTO candidates (feed, board, name, industry, found_at) VALUES ($feed, $board, $name, $industry, $now)
              ON CONFLICT (feed, lower(board)) DO UPDATE
              SET name = coalesce(name, excluded.name), industry = coalesce(industry, excluded.industry)
              WHERE (name IS NULL AND excluded.name IS NOT NULL) OR (industry IS NULL AND excluded.industry IS NOT NULL)
            """, ("feed", ""), ("board", ""), ("name", null), ("industry", null), ("now", Now));
        foreach (var board in boards)
        {
            (save.Parameters[0].Value, save.Parameters[1].Value) = (board.Feed, board.Board);
            (save.Parameters[2].Value, save.Parameters[3].Value) = (Db.Stored(board.Name), Db.Stored(board.Industry));
            save.ExecuteNonQuery();
            if (board.Industry is not null)
                db.Run("UPDATE sources SET industry = $industry WHERE feed = $feed AND lower(board) = lower($board) AND industry IS NULL",
                    ("industry", board.Industry), ("feed", board.Feed), ("board", board.Board));
        }
        if (searched) db.Run("INSERT INTO candidate_searches (at) VALUES ($now)", ("now", Now));
        return (int)(db.Number("SELECT count(*) FROM candidates") - before);
    });

    public CandidateTotals CandidateTotals() => Database.Read(db => db.First(
        """
        SELECT count(*) AS known, count(*) FILTER (WHERE state = 'waiting' AND checked_at IS NULL) AS unchecked,
          count(*) FILTER (WHERE state = 'added') AS added, (SELECT max(at) FROM candidate_searches) AS last_search_at
        FROM candidates
        """, row => new CandidateTotals(row.Number("known"), row.Number("unchecked"), row.Number("added"), row.TimeOrNull("last_search_at"))))!;

    /// <summary>Whether the finder should look for companies nobody added.</summary>
    public bool WantsCompanies() => Database.Read(db => IsSetUp(db) && Profile(db).FindCompanies);

    private const string Favored = "coalesce(c.industry IN (SELECT value FROM json_each((SELECT industries FROM profile))), 0)";

    /// <summary>Boards to look at now, those in an industry the user asked for first. None if they don't want companies added.</summary>
    public Handout<Candidate> DueCandidates(IEnumerable<string> feeds, int limit = 40)
    {
        var data = DataId;
        return new(data, Database.Read(db => !IsSetUp(db) ? [] : db.All(
            $"""
            SELECT c.id, c.feed, c.board, c.name, c.industry FROM candidates c
             WHERE (SELECT find_companies FROM profile) AND c.state = 'waiting'
               AND c.feed IN (SELECT value FROM json_each($feeds)) AND (c.checked_at IS NULL OR c.checked_at < $before)
             ORDER BY {Favored} DESC, c.checked_at NULLS FIRST, c.id LIMIT $limit
            """,
            row => new Candidate(row.Id("id"), row.Text("feed"), row.Text("board"), row.TextOrNull("name"), row.TextOrNull("industry")),
            ("feeds", Json.Write(feeds)), ("before", Now - candidateInterval), ("limit", limit))));
    }

    /// <summary>What the finder saw on a board. With a matching job, or in an industry the user asked for, it becomes a source.</summary>
    public Source? FinishCandidate(long id, string url, int matches, string? name = null, bool gone = false, DataId? from = null)
    {
        url = WebAddress.Clean(url);
        return Database.Write(db =>
        {
            Check(from);
            var known = db.First($"SELECT c.*, {Favored} AS favored FROM candidates c WHERE c.id = $id",
                row => new
                {
                    Feed = row.Text("feed"), Board = row.Text("board"), Name = row.TextOrNull("name"), Industry = row.TextOrNull("industry"),
                    State = row.Text("state"), Favored = row.Flag("favored"),
                }, ("id", id)) ?? throw new Problem("No such candidate");
            var wanted = !gone && (matches > 0 || known.Favored);
            db.Run("UPDATE candidates SET checked_at = $now, state = $state WHERE id = $id",
                ("now", Now), ("state", gone ? "gone" : wanted ? "added" : "waiting"), ("id", id));
            if (!wanted || known.State == "added") return null;
            var added = db.Run(
                """
                INSERT INTO sources (name, url, reader, feed, board, imported, industry, created_at)
                  SELECT $name, $url, 'finder', $feed, $board, 1, $industry, $now
                   WHERE NOT EXISTS (SELECT 1 FROM sources WHERE feed = $feed AND lower(board) = lower($board))
                  ON CONFLICT (url) DO NOTHING
                """,
                ("name", known.Name ?? name?.OrNull() ?? WebAddress.Name(url)), ("url", url), ("feed", known.Feed), ("board", known.Board),
                ("industry", known.Industry), ("now", Now));
            return added > 0 ? Source(db, db.LastId) : null;
        });
    }
}
