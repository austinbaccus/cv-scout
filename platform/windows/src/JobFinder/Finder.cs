using System.Collections.Concurrent;

namespace CVScout.JobFinder;

/// <summary>
/// The finder: step 1 of finding jobs. It reads the job sites that are due and have a public feed, and hands over the postings. Every site
/// is read again after some hours, and new sites, and ones someone asked for, within seconds. In between, it looks at the boards of
/// companies nobody added, and reports the ones with matching jobs. It keeps nothing of its own, so it can stop at any time and carry on at
/// the next start.
/// </summary>
public sealed class Finder
{
    private const int AtOnce = 4;
    private const int PauseSeconds = 10;
    private static readonly TimeSpan oldest = TimeSpan.FromDays(30);
    private static readonly TimeSpan searchInterval = TimeSpan.FromDays(30);

    private readonly Store store;
    private readonly string? companies;
    private readonly TimeSpan interval;
    private readonly Web web;
    private readonly Action<string> report;
    private readonly Clock clock;
    private readonly Paces paces;

    // Only the quick loop uses these two.
    private bool knowsShipped;
    private DateTimeOffset nextSearch;

    /// <summary>How often a board's server refused to answer.</summary>
    private readonly ConcurrentDictionary<long, int> refusals = new();

    /// <param name="companies">The table of company boards that comes with the app.</param>
    /// <param name="interval">How long after a site was read it's read again.</param>
    /// <param name="report">What it did, for the log. Never the names of sites or jobs, because those say something about the user.</param>
    public Finder(Store store, string? companies, TimeSpan interval, Action<string> report) : this(store, companies, interval, Web.Live(), report, Clock.Real) { }

    internal Finder(Store store, string? companies, TimeSpan interval, Web web, Action<string> report, Clock clock)
    {
        (this.store, this.companies, this.interval, this.web, this.report, this.clock) = (store, companies, interval, web, report, clock);
        paces = new(clock);
    }

    /// <summary>
    /// Works until it's told to stop. The systems that have to be asked slowly get a loop of their own, so the others don't wait for them.
    /// </summary>
    public Task Run(CancellationToken stop) => Task.WhenAll(Task.Run(() => Loop(Kind.Quick, stop)), Task.Run(() => Loop(Kind.Slow, stop)));

    /// <param name="Helping">How much it takes on between two looks for something more urgent.</param>
    internal sealed record Kind(string[] Feeds, int Helping)
    {
        public static readonly Kind Quick = new(JobFinder.Feeds.Quick, 40);
        public static readonly Kind Slow = new(JobFinder.Feeds.Slow, 4);
    }

    private async Task Loop(Kind kind, CancellationToken stop)
    {
        var isWell = true;
        while (!stop.IsCancellationRequested)
        {
            var done = 0;
            try
            {
                done = await ReadSources(kind, stop).ConfigureAwait(false) + await LookForCompanies(kind, stop).ConfigureAwait(false);
                isWell = true;
            }
            catch (Exception error)
            {
                // Said once, or it would fill the log while this computer isn't connected.
                if (isWell && !stop.IsCancellationRequested) report($"The finder has to wait: {Reason(error)}");
                isWell = false;
            }
            try { await clock.Sleep(done > 0 && isWell ? 1 : PauseSeconds, stop).ConfigureAwait(false); } catch (OperationCanceledException) { }
        }
    }

    /// <summary>A problem's own words only when they were written here. Others can have names in them.</summary>
    private static string Reason(Exception error) => error is Offline ? error.Message : error.GetType().Name;

    // Sources

    /// <summary>Reads some of the sources that are due, those the user chose first. Returns how many.</summary>
    internal async Task<int> ReadSources(Kind kind, CancellationToken stop = default)
    {
        var work = store.DueSources(SourceReader.Finder, interval);
        var due = work.Items.Where(source => Feeds.Slow.Contains(source.Feed) == (kind == Kind.Slow)).Take(kind.Helping).ToList();
        if (due.Count == 0) return 0;
        var filter = new Filter(store.Profile());
        await Each(due, source => Read(source, filter, work.DataId, stop), stop).ConfigureAwait(false);
        report($"The finder read {due.Count} {(due.Count == 1 ? "site" : "sites")}");
        return due.Count;
    }

    private async Task Read(Source source, Filter filter, DataId data, CancellationToken stop)
    {
        try
        {
            if (source.Reader == SourceReader.Detect)
            {
                var found = await Feeds.Detect(source.Url, web, stop).ConfigureAwait(false);
                source = store.SetReader(source.Id, source.Url, found?.Feed, found?.Name, data);
                // The other loop reads this one.
                if (Feeds.Slow.Contains(found?.Feed)) return;
            }
            // A site without a feed is for an agent.
            if (source is not { Feed: { } feed, Board: { } name }) return;
            try
            {
                await Save(source, new(feed, name), filter, data, stop).ConfigureAwait(false);
            }
            catch (SiteProblem problem)
            {
                store.FinishCheck(source.Id, problem.Message, gone: problem is NoSuchBoard, data);
            }
        }
        catch (Problem)
        {
            // The source was changed or removed while it was being read, or other data was imported. It's handed out again if it's due.
        }
        catch (Exception error) when (error is not (OperationCanceledException or Offline or ObjectDisposedException))
        {
            stop.ThrowIfCancellationRequested();
            report($"The finder couldn't save what it read: {Reason(error)}");
            // It waits for its next turn, or it would be tried again and again.
            try { store.FinishCheck(source.Id, "The jobs on this site couldn't be saved", from: data); } catch (Problem) { }
        }
    }

    private async Task Save(Source source, Board board, Filter filter, DataId data, CancellationToken stop)
    {
        SearchResult found;
        if (Feeds.Slow.Contains(board.Feed))
        {
            var saved = store.SavedPostings(source.Id, data).Select(posting => (posting.Url, posting is { Open: true, Status: not JobStatus.Rejected })).ToList();
            var site = Searched.Site(board, web, paces, store.Now);
            found = await Searched.Read(site, saved, filter, stop, source.Imported ? store.Now - oldest : null).ConfigureAwait(false);
        }
        else
        {
            var postings = await Feeds.Read(board, web, stop).ConfigureAwait(false);
            postings = await Feeds.LinkedToOwnSite(postings, board, source.Url, web, stop).ConfigureAwait(false);
            found = new([.. postings], [], postings.Length);
        }
        var judged = found.Postings.Select(posting => filter.Judged(posting, source.Industry));
        // The records of an imported site leave out mismatches that come without their text.
        if (source.Imported && !Feeds.Slow.Contains(board.Feed))
            judged = judged.Select(posting => posting.Rejection is null ? posting : posting with { Description = null });
        // Quitting halfway through may not look like an empty site.
        stop.ThrowIfCancellationRequested();
        store.SavePostings([.. judged], source.Id, complete: true, found.StillOpen, found.Listed, data);
        store.FinishCheck(source.Id, from: data);
    }

    // Companies nobody added

    /// <summary>Learns of new boards when it's time, then checks some of the known ones. Returns how many it checked.</summary>
    internal async Task<int> LookForCompanies(Kind kind, CancellationToken stop = default)
    {
        if (kind == Kind.Quick)
        {
            LearnShipped();
            await SearchTheWeb(stop).ConfigureAwait(false);
        }
        var work = store.DueCandidates(kind.Feeds, kind.Helping);
        if (work.Items.Count == 0) return 0;
        var filter = new Filter(store.Profile());
        await Each(work.Items, candidate => Check(candidate, filter, work.DataId, stop), stop).ConfigureAwait(false);
        return work.Items.Count;
    }

    private void LearnShipped()
    {
        if (knowsShipped) return;
        if (companies is not null) Learn(Discover.BoardsInTable(File.ReadAllText(companies)));
        knowsShipped = true;
    }

    /// <summary>In parts, so that the window never waits long to save something of its own.</summary>
    private void Learn(IEnumerable<FoundBoard> boards)
    {
        var added = boards.Chunk(2000).Sum(part => store.AddCandidates(part));
        if (added > 0) report($"The finder learned of {added} companies");
    }

    private async Task SearchTheWeb(CancellationToken stop)
    {
        var now = store.Now;
        // Nobody asked for companies yet, or they don't want any.
        if (now < nextSearch || !store.WantsCompanies()) return;
        if (store.CandidateTotals().LastSearchAt + searchInterval is { } next && next > now)
        {
            nextSearch = next;
            return;
        }
        nextSearch = now.AddDays(1);
        try
        {
            Learn(await Discover.SearchTheWeb(web, stop).ConfigureAwait(false));
            store.AddCandidates([], searched: true);
        }
        catch (Offline)
        {
            nextSearch = now;
            throw;
        }
        catch (SiteProblem error)
        {
            report($"The finder couldn't search the web for companies, and tries again tomorrow: {Reason(error)}");
        }
    }

    /// <summary>Sees whether a company has a matching job. A problem leaves it for its next turn, a month later.</summary>
    private async Task Check(Candidate candidate, Filter filter, DataId data, CancellationToken stop)
    {
        var board = new Board(candidate.Feed, candidate.Board);
        var since = store.Now - oldest;
        var (matches, name, isGone) = (0, (string?)null, false);
        try
        {
            if (Feeds.Slow.Contains(board.Feed))
            {
                (matches, name) = await Searched.Peek(Searched.Site(board, web, paces, store.Now), filter, since, stop).ConfigureAwait(false);
            }
            else
            {
                var fitting = (await Feeds.Read(board, web, stop).ConfigureAwait(false)).Where(posting => filter.Fits(posting, since)).ToList();
                (matches, name) = (fitting.Count, fitting.Select(posting => posting.Company).FirstOrDefault(company => company is not null));
            }
        }
        catch (NoSuchBoard)
        {
            isGone = true;
        }
        catch (SiteBusy)
        {
            // Tried again soon, but not forever, or a few such boards would keep the others waiting.
            if (refusals.AddOrUpdate(candidate.Id, 1, (_, count) => count + 1) < 3) return;
        }
        catch (SiteProblem)
        {
            // Nothing to say about it: the user never saw this company.
        }
        try
        {
            store.FinishCandidate(candidate.Id, Feeds.Address(board), matches, name, isGone, data);
        }
        catch (Problem)
        {
            // Other data was imported in the meantime, or the board's name makes no address.
        }
    }

    /// <summary>Does something with each item, a few at a time. Stops at the first error.</summary>
    private static Task Each<T>(IEnumerable<T> items, Func<T, Task> work, CancellationToken stop) =>
        Parallel.ForEachAsync(items, new ParallelOptions { MaxDegreeOfParallelism = AtOnce, CancellationToken = stop }, async (item, _) => await work(item).ConfigureAwait(false));
}
