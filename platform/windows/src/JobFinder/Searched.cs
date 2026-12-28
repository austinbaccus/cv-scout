using System.Net.Http.Json;
using System.Text.RegularExpressions;

namespace CVScout.JobFinder;

/// <summary>
/// A site whose list leaves out the text of each posting. Big employers have thousands there, so it's searched for software jobs, and only
/// the postings whose title fits are opened.
/// </summary>
internal abstract class SearchedSite(Web web, Pace pace)
{
    public abstract int PageSize { get; }
    public abstract int MostPages { get; }

    /// <summary>Per read. The rest is for the next ones.</summary>
    public abstract int MostOpened { get; }

    /// <summary>What a posting is called here, however its address is written. null if it isn't from here.</summary>
    public abstract string? Key(string url);

    /// <summary>One page of results, and how many there are in all.</summary>
    public abstract Task<(Posting[] Postings, int Total)> Page(string search, int number, CancellationToken stop);

    /// <summary>A posting with everything in it, or null if it's gone.</summary>
    public abstract Task<Posting?> Open(string key, CancellationToken stop);

    /// <summary>A request to a site that has to be asked slowly. null when there's nothing at the address.</summary>
    protected async Task<SiteData?> Ask(string url, CancellationToken stop, object? body = null)
    {
        for (var attempt = 0; attempt < 3; attempt++)
        {
            await pace.Wait(stop).ConfigureAwait(false);
            var answer = await web.Ask(url, 30, stop, body is null ? HttpMethod.Get : HttpMethod.Post, body is null ? null : JsonContent.Create(body),
                ("Accept", "application/json")).ConfigureAwait(false);
            if (answer.Status == 429)
            {
                pace.Refused();
                continue;
            }
            pace.Allowed();
            if (answer.Status is 404 or 410) return null;
            if (answer.IsError) throw new SiteProblem($"The site answered with error {answer.Status}");
            return SiteData.Parse(answer.Body) ?? throw new SiteProblem("The site sent something unexpected");
        }
        throw new SiteBusy();
    }
}

internal sealed class Workday : SearchedSite
{
    public override int PageSize => 20; // Asking for more returns an empty list.
    public override int MostPages => 5;
    public override int MostOpened => 12; // Workday is slow, and only twelve jobs of a company are up for review at a time.

    private readonly string home;
    private readonly string api;
    private readonly Regex ownPath;
    private readonly DateTimeOffset now;
    private Dictionary<string, string[]>? filters;

    /// <param name="board">The tenant, its data center and the name of the site, such as "selinc.wd1/SEL".</param>
    public static Workday At(string board, Web web, Paces paces, DateTimeOffset now) =>
        board.Split('/') is [var host, var site and not ""] && host.Split('.', 2) is [var tenant and not "", var server and not ""]
            ? new(host, tenant, site, web, paces.Workday(server), now) : throw new SiteProblem($"“{board}” isn't a Workday site");

    private Workday(string host, string tenant, string site, Web web, Pace pace, DateTimeOffset now) : base(web, pace)
    {
        (home, this.now) = (Home($"{host}/{site}"), now);
        api = $"https://{host}.myworkdayjobs.com/wday/cxs/{tenant}/{site}";
        ownPath = Pattern.Loose($"/{Regex.Escape(site)}(/job/.+?)(?:/apply.*)?$");
    }

    public static string Home(string board)
    {
        var parts = board.Split('/', 2);
        return $"https://{parts[0]}.myworkdayjobs.com/{parts.ElementAtOrDefault(1)}";
    }

    public override string? Key(string url) => ownPath.Match(url.Split('?')[0]) is { Success: true } match ? match.Groups[1].Value : null;

    public override async Task<(Posting[], int)> Page(string search, int number, CancellationToken stop)
    {
        var data = await Results(search, number, stop).ConfigureAwait(false);
        if (filters is null)
        {
            filters = UsFilter(data["facets"].Items);
            if (filters.Count > 0) data = await Results(search, number, stop).ConfigureAwait(false);
        }
        var postings =
            from job in data.NeededList("jobPostings")
            let place = job["locationsText"].Text
            where job["externalPath"].Text is not null && job["title"].Text is not null
            select new Posting(home + job["externalPath"].Text, job["title"].Text!)
            {
                // "3 Locations" doesn't say where.
                Location = place is null || severalPlaces.IsMatch(place) ? null : place, PostedAt = Posted(job["postedOn"].Text, now),
            };
        return ([.. postings], (int)(data["total"].Whole ?? 0));
    }

    private async Task<SiteData> Results(string search, int number, CancellationToken stop) =>
        await Ask($"{api}/jobs", stop, new { appliedFacets = filters ?? [], limit = PageSize, offset = number * PageSize, searchText = search }).ConfigureAwait(false)
        ?? throw new NoSuchBoard($"Workday has no site at {home}");

    public override async Task<Posting?> Open(string key, CancellationToken stop)
    {
        if (await Ask(api + key, stop).ConfigureAwait(false) is not { } data) return null;
        var job = data["jobPostingInfo"];
        var text = Html.Text(job["jobDescription"].Text ?? "");
        var country = job["jobRequisitionLocation"]["country"]["descriptor"].Text ?? job["country"]["descriptor"].Text;
        var location = string.Join("; ", job["additionalLocations"].Items.Prepend(job["location"]).Select(place => place.Text).OfType<string>().Distinct()).OrNull();
        if (country is not null && location?.Contains(country, StringComparison.OrdinalIgnoreCase) != true)
            location = location is null ? country : $"{location}, {country}";
        var pay = Pay.In(text);
        bool RemoteTypeHas(string word) => job["remoteType"].Text!.Contains(word, StringComparison.OrdinalIgnoreCase);
        return new(home + key, job.Needed("title"))
        {
            Company = companyNumber.Replace(data["hiringOrganization"]["name"].Text ?? "", "").OrNull(), Location = location,
            Workplace = job["remoteType"].Text is null ? null
                : RemoteTypeHas("hybrid") || RemoteTypeHas("flex") ? Workplace.Hybrid : RemoteTypeHas("remote") ? Workplace.Remote : Workplace.Onsite,
            PayMin = pay?.Low, PayMax = pay?.High, Description = text.OrNull(), ApplyUrl = $"{home}{key}/apply", PostedAt = Feeds.Day(job["startDate"].Text),
        };
    }

    private static readonly Regex severalPlaces = Pattern.Exact("^[0-9]+ Locations?$");
    private static readonly Regex companyNumber = Pattern.Exact(@"^[\d\s-]+");
    private static readonly Regex daysAgo = Pattern.Loose(@"([0-9]{1,4})(\+?) days? ago");

    /// <summary>Workday uses the same id for a country at every company.</summary>
    internal const string UsId = "bc33aa3152ec42d4995f4791a106ed09";

    /// <summary>The site's own country filter set to the US. Without one, the finder's filter goes by the place's name.</summary>
    private static Dictionary<string, string[]> UsFilter(IEnumerable<SiteData> facets)
    {
        foreach (var facet in facets)
        {
            if (facet["facetParameter"].Text is { } name && facet["values"].Items.Any(value => value["id"].Text == UsId)) return new() { [name] = [UsId] };
            var nested = UsFilter(facet["values"].Items.Where(value => value["values"].IsList));
            if (nested.Count > 0) return nested;
        }
        return [];
    }

    /// <summary>Workday says "Posted Today", "Posted Yesterday", "Posted 5 Days Ago" or "Posted 30+ Days Ago".</summary>
    internal static DateTimeOffset? Posted(string? text, DateTimeOffset now)
    {
        if (text is null) return null;
        if (text.Contains("today", StringComparison.OrdinalIgnoreCase)) return now;
        if (text.Contains("yesterday", StringComparison.OrdinalIgnoreCase)) return now.AddDays(-1);
        return daysAgo.Match(text) is { Success: true } match ? now.AddDays(-int.Parse(match.Groups[1].Value) - match.Groups[2].Length) : null;
    }
}

/// <param name="board">The company's identifier, such as "LLNL".</param>
internal sealed class SmartRecruiters(string board, Web web, Paces paces) : SearchedSite(web, paces.SmartRecruiters)
{
    public override int PageSize => 100;
    public override int MostPages => 10;
    public override int MostOpened => 100;

    private static readonly Regex number = Pattern.Exact(@"smartrecruiters\.com/[^/]+/([0-9]+)");
    private readonly string home = $"https://jobs.smartrecruiters.com/{board.InAddress()}";
    private readonly string api = $"https://api.smartrecruiters.com/v1/companies/{board.InAddress()}/postings";

    public override string? Key(string url) => number.Match(url) is { Success: true } match ? match.Groups[1].Value : null;

    public override async Task<(Posting[], int)> Page(string search, int number, CancellationToken stop)
    {
        // A company that doesn't exist looks like one without jobs.
        var url = $"{api}?q={search.InAddress()}&country=us&limit={PageSize}&offset={number * PageSize}";
        return await Ask(url, stop).ConfigureAwait(false) is { } data ? ([.. data["content"].Items.Select(Posting)], (int)(data["totalFound"].Whole ?? 0)) : ([], 0);
    }

    private Posting Posting(SiteData job)
    {
        var place = job["location"];
        return new($"{home}/{job.Needed("id")}", job.Needed("name"))
        {
            Company = job["company"]["name"].Text,
            Location = place["fullLocation"].Text ?? string.Join(", ", new[] { place["city"].Text, place["region"].Text }.OfType<string>()).OrNull(),
            Workplace = place["remote"].IsTrue ? Workplace.Remote : place["hybrid"].IsTrue ? Workplace.Hybrid : null, PostedAt = Feeds.Day(job["releasedDate"].Text),
        };
    }

    /// <summary>The parts of a posting, in the order the site shows them.</summary>
    private static readonly string[] sections = ["companyDescription", "jobDescription", "qualifications", "additionalInformation"];

    public override async Task<Posting?> Open(string key, CancellationToken stop)
    {
        if (await Ask($"{api}/{key}", stop).ConfigureAwait(false) is not { } job || job["active"].IsFalse) return null;
        var text = string.Join("\n\n",
            from part in job["jobAd"]["sections"].Fields
            orderby Array.IndexOf(sections, part.Name) is >= 0 and var place ? place : sections.Length
            where part.Value["text"].Text is not null
            select $"{part.Value["title"].Text}\n{Html.Text(part.Value["text"].Text!)}".Trim());
        var pay = Pay.In(text);
        return Posting(job) with { ApplyUrl = job["applyUrl"].Text, PayMin = pay?.Low, PayMax = pay?.High, Description = text.OrNull() };
    }
}

/// <param name="Postings">The ones that aren't saved yet.</param>
/// <param name="StillOpen">The addresses of saved ones that are still up.</param>
/// <param name="Listed">How many the site lists.</param>
internal sealed record SearchResult(List<Posting> Postings, List<string> StillOpen, int Listed);

internal static class Searched
{
    private static readonly string[] searches = ["software engineer", "software developer", "AI engineer"];
    private const int PagesToPeekAt = 2;

    public static SearchedSite Site(Board board, Web web, Paces paces, DateTimeOffset now) =>
        board.Feed == "workday" ? Workday.At(board.Name, web, paces, now) : new SmartRecruiters(board.Name, web, paces);

    /// <param name="saved">The saved postings, with whether each still matters.</param>
    /// <param name="oldest">Postings from before this moment stay unopened.</param>
    public static async Task<SearchResult> Read(
        SearchedSite site, IReadOnlyCollection<(string Url, bool Matters)> saved, Filter filter, CancellationToken stop, DateTimeOffset? oldest = null)
    {
        var listed = 0;
        var found = new OrderedDictionary<string, Posting>();
        foreach (var search in searches)
        {
            for (var number = 0; number < site.MostPages; number++)
            {
                var (postings, total) = await site.Page(search, number, stop).ConfigureAwait(false);
                if (search == searches[0] && number == 0) listed = total;
                foreach (var posting in postings)
                    if (site.Key(posting.Url) is { } key) found[key] = posting;
                // Results come best first, so a page without a fitting title is the last one worth reading.
                var hasFit = postings.Any(posting => filter.Fits(new(posting.Url, posting.Title)));
                if (!hasFit || (number + 1) * site.PageSize >= total) break;
            }
        }

        var known = saved.Select(posting => site.Key(posting.Url)).ToHashSet();
        var fresh = found.Where(posting => !known.Contains(posting.Key)).ToLookup(posting => filter.Fits(posting.Value, oldest));
        // The newest first. The rest stay unknown here, so the next reads take them.
        var results = new List<Posting>();
        foreach (var (key, posting) in fresh[true].OrderByDescending(posting => posting.Value.PostedAt?.UtcDateTime.Date).Take(site.MostOpened))
            results.Add(await site.Open(key, stop).ConfigureAwait(false) ?? posting);
        results.AddRange(fresh[false].Select(posting => posting.Value));

        // A search can leave out a posting that's still up, so only its own page tells whether it closed. An address that isn't recognized
        // here was saved by an agent, and can't be checked.
        var stillOpen = new List<string>();
        foreach (var (url, matters) in saved)
        {
            var isOpen = site.Key(url) is not { } key ? matters
                : found.ContainsKey(key) || (matters && await site.Open(key, stop).ConfigureAwait(false) is not null);
            if (isOpen) stillOpen.Add(url);
        }
        return new(results, stillOpen, listed);
    }

    /// <summary>How many jobs fit on the first pages, and the company's name. 0 unless one of them still fits when it's opened.</summary>
    public static async Task<(int Matches, string? Company)> Peek(SearchedSite site, Filter filter, DateTimeOffset oldest, CancellationToken stop)
    {
        for (var number = 0; number < PagesToPeekAt; number++)
        {
            var (postings, total) = await site.Page(searches[0], number, stop).ConfigureAwait(false);
            var fitting = postings.Where(posting => filter.Fits(posting, oldest)).ToList();
            foreach (var posting in fitting.Take(3))
                if (site.Key(posting.Url) is { } key && await site.Open(key, stop).ConfigureAwait(false) is { } opened && filter.Fits(opened, oldest))
                    return (fitting.Count, opened.Company);
            if ((number + 1) * site.PageSize >= total) break;
        }
        return (0, null);
    }
}
