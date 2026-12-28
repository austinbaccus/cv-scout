using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace CVScout.JobFinder;

/// <summary>A company's board on a hiring system.</summary>
internal sealed record Board(string Feed, string Name);

/// <summary>
/// The public job feeds of Greenhouse, Lever and Ashby, which give a company's whole list. Searched.cs has Workday and SmartRecruiters.
/// A source is only an address. <see cref="Detect"/> works out whether one of these feeds is behind it. Sites without one are left to an
/// agent that browses.
/// </summary>
internal static class Feeds
{
    /// <summary>The systems whose feed has everything.</summary>
    public static readonly string[] Quick = ["greenhouse", "lever", "ashby"];

    /// <summary>The ones that have to be searched slowly.</summary>
    public static readonly string[] Slow = ["workday", "smartrecruiters"];

    private const int LongestPage = 3_000_000;
    private const string Name = "([A-Za-z0-9][A-Za-z0-9._%-]*)";
    private static readonly (string Feed, Regex Address)[] addresses =
    [
        ("greenhouse", Pattern.Exact($@"(?:job-)?boards\.greenhouse\.io/embed/job_(?:board|app)(?:/js)?\?(?:[^""'\s]*&)?for={Name}")),
        ("greenhouse", Pattern.Exact($@"boards-api\.greenhouse\.io/v1/boards/{Name}")),
        ("greenhouse", Pattern.Exact($@"\b(?:job-)?boards\.greenhouse\.io/(?!embed\b|v1\b){Name}")),
        ("lever", Pattern.Exact($@"\bjobs\.lever\.co/{Name}")),
        ("lever", Pattern.Exact($@"\bapi\.lever\.co/v0/postings/{Name}")),
        ("ashby", Pattern.Exact($@"\bjobs\.ashbyhq\.com/{Name}")),
        ("ashby", Pattern.Exact($@"\bapi\.ashbyhq\.com/posting-api/job-board/{Name}")),
        ("smartrecruiters", Pattern.Exact($@"\b(?:jobs|careers)\.smartrecruiters\.com/(?!oneclick-ui\b|sr-jobs\b|external-referrals\b){Name}")),
        ("smartrecruiters", Pattern.Exact($@"\bapi\.smartrecruiters\.com/v1/companies/{Name}")),
        // The tenant with its data center, and the site: "selinc.wd1/SEL".
        ("workday", Pattern.Exact(
            @"\b([\w-]+\.wd[0-9]+)\.myworkdayjobs\.com/(?:wday/cxs/[\w-]+/)?(?:[a-z]{2}-[A-Z]{2}/)?(?!wday\b|[a-z]{2}-[A-Z]{2}\b)([\w-]+)")),
    ];

    /// <summary>The company's own page on the system.</summary>
    public static string Address(Board board)
    {
        var name = board.Name.InAddress(keeping: '/');
        return board.Feed switch
        {
            "greenhouse" => $"https://job-boards.greenhouse.io/{name}",
            "lever" => $"https://jobs.lever.co/{name}",
            "ashby" => $"https://jobs.ashbyhq.com/{name}",
            "workday" => Workday.Home(board.Name),
            _ => $"https://jobs.smartrecruiters.com/{name}",
        };
    }

    /// <summary>The one board that an address or a page points to. null if there are none or several.</summary>
    public static Board? BoardIn(string text)
    {
        var found = addresses.SelectMany(kind => kind.Address.Matches(text).Select(match =>
            new Board(kind.Feed, string.Join('/', match.Groups.Values.Skip(1).Select(group => group.Value)).TrimEnd('.')))).Distinct().Take(2).ToList();
        return found.Count == 1 ? found[0] : null;
    }

    /// <summary>The board behind a site: named by its address, or linked from its page.</summary>
    public static async Task<Board?> Detect(string url, Web web, CancellationToken stop)
    {
        if (BoardIn(url) is { } named) return named;
        try
        {
            var answer = await web.Ask(url, 10, stop).ConfigureAwait(false);
            if (answer.IsError) return null;
            if (answer.Url is { } address && BoardIn(address.AbsoluteUri) is { } sentTo) return sentTo;
            var page = Encoding.UTF8.GetString(answer.Body.AsSpan(0, Math.Min(answer.Body.Length, LongestPage)));
            return BoardIn(Html.Unescaped(page).Replace(@"\/", "/"));
        }
        catch (SiteProblem)
        {
            return null;
        }
    }

    /// <summary>Everything a company lists.</summary>
    public static async Task<Posting[]> Read(Board board, Web web, CancellationToken stop)
    {
        var name = board.Name.InAddress(keeping: '%');
        var url = board.Feed switch
        {
            "greenhouse" => $"https://boards-api.greenhouse.io/v1/boards/{name}/jobs?content=true&pay_transparency=true",
            "lever" => $"https://api.lever.co/v0/postings/{name}?mode=json",
            "ashby" => $"https://api.ashbyhq.com/posting-api/job-board/{name}?includeCompensation=true",
            _ => throw new SiteProblem($"The finder doesn't know the system “{board.Feed}”"),
        };
        var answer = await web.Ask(url, 60, stop).ConfigureAwait(false);
        if (answer.Status == 404) throw new NoSuchBoard($"{char.ToUpperInvariant(board.Feed[0])}{board.Feed[1..]} has no board called “{board.Name}”");
        if (answer.IsError) throw new SiteProblem($"The {board.Feed} feed answered with error {answer.Status}");
        var data = SiteData.Parse(answer.Body) ?? throw new SiteProblem($"The {board.Feed} feed sent something unexpected");
        return [.. board.Feed switch { "greenhouse" => Greenhouse(data, board.Name), "lever" => Lever(data), _ => Ashby(data) }];
    }

    /// <summary>
    /// Some companies turn off their public Ashby pages and only show the jobs inside their own site. The feed still links to the pages that
    /// are off, so point to the company's site and to the form inside it instead.
    /// </summary>
    public static async Task<Posting[]> LinkedToOwnSite(Posting[] postings, Board board, string site, Web web, CancellationToken stop)
    {
        if (board.Feed != "ashby" || site.Contains("ashbyhq.com") || postings.Length == 0) return postings;
        var page = Address(board);
        if ((await web.Ask(page, 20, stop).ConfigureAwait(false)).Status != 404) return postings;
        var parts = new UriBuilder(site);
        var others = parts.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries)
            .Where(item => !item.StartsWith("ashby_jid=", StringComparison.Ordinal)).ToList();
        return [.. postings.Select(posting =>
        {
            var id = posting.Url.Split('/')[^1];
            parts.Query = string.Join('&', others.Append($"ashby_jid={id}"));
            return posting with { Url = parts.Uri.AbsoluteUri, ApplyUrl = $"{page}/{id}/application?embed=js" };
        })];
    }

    // One reader for each system

    private static IEnumerable<Posting> Greenhouse(SiteData data, string board) => data.NeededList("jobs").Select(job =>
    {
        var description = Html.Text(Html.Unescaped(job["content"].Text ?? ""));
        var location = GreenhouseLocation(job);
        var pay = Pay.Spanning(job["pay_input_ranges"].Items.Where(range => range["currency_type"].Text == "USD")
            .Select(range => Pay.Of(range["min_cents"].Whole / 100, range["max_cents"].Whole / 100))) ?? Pay.In(description);
        // One type, or a list of them.
        var type = job["metadata"].Items.FirstOrDefault(fact => fact["name"].Text?.Contains("location type", StringComparison.OrdinalIgnoreCase) == true)["value"];
        var types = string.Join(", ", type.Items.Prepend(type).Select(item => item.Text).OfType<string>());
        return new Posting(job.Needed("absolute_url"), job.Needed("title"))
        {
            Company = job["company_name"].Text, Location = location, Workplace = Workplaces.In(types) ?? Workplaces.In(location), PayMin = pay?.Low,
            PayMax = pay?.High, Description = description, ApplyUrl = job["id"].Id is { } id ? $"https://job-boards.greenhouse.io/{board}/jobs/{id}" : null,
            PostedAt = Day(job["first_published"].Text ?? job["updated_at"].Text),
        };
    });

    private static readonly Regex vaguePlace = Pattern.Loose(@"^(hybrid|remote|distributed|on-?site|in-?office|n/a|location|[\s;,/])*$");

    /// <summary>The location, plus the office names when it only says something like "Hybrid".</summary>
    private static string? GreenhouseLocation(SiteData job)
    {
        var location = job["location"]["name"].Text;
        var offices = string.Join("; ", job["offices"].Items.Select(office => office["name"].Text).OfType<string>().Distinct());
        if (offices == "" || !vaguePlace.IsMatch(location ?? "")) return location;
        return location is null ? offices : $"{location}: {offices}";
    }

    private static IEnumerable<Posting> Lever(SiteData data) => !data.IsList ? throw new SiteProblem("The lever feed sent something unexpected") : data.Items.Select(job =>
    {
        var places = job["categories"]["allLocations"].Items.Select(place => place.Text).OfType<string>().ToList();
        var location = places.Count > 0 ? string.Join("; ", places) : job["categories"]["location"].Text;
        if (job["country"].Text == "US" && location?.Contains("US") == false) location += ", US";
        var lists = job["lists"].Items.Select(list => $"{list["text"].Text}\n{Html.Text(list["content"].Text ?? "")}");
        var description = string.Join("\n\n", lists.Prepend(job["descriptionPlain"].Text).Append(job["additionalPlain"].Text).OfType<string>());
        var salary = job["salaryRange"];
        var isYearly = salary["currency"].Text == "USD" && salary["interval"].Text?.Contains("year") == true;
        var pay = (isYearly ? Pay.Spanning([Pay.Of(salary["min"].Whole, salary["max"].Whole)]) : null) ?? Pay.In(description);
        return new Posting(job.Needed("hostedUrl"), job.Needed("text"))
        {
            Location = location, Workplace = Workplaces.In(job["workplaceType"].Text) ?? Workplaces.In(location), PayMin = pay?.Low, PayMax = pay?.High,
            Description = description, ApplyUrl = job["applyUrl"].Text,
            PostedAt = job["createdAt"].Whole is { } time and > 0 and < 100_000_000_000_000 ? DateTimeOffset.FromUnixTimeMilliseconds(time) : null,
        };
    });

    private static IEnumerable<Posting> Ashby(SiteData data) => data.NeededList("jobs").Where(job => !job["isListed"].IsFalse).Select(job =>
    {
        var location = string.Join("; ", job["secondaryLocations"].Items.Prepend(job).Select(AshbyPlace).OfType<string>().Distinct()).OrNull();
        var description = job["descriptionPlain"].Text ?? Html.Text(job["descriptionHtml"].Text ?? "");
        var pay = Pay.Spanning(
            from tier in job["compensation"]["compensationTiers"].Items
            from part in tier["components"].Items
            where part["compensationType"].Text == "Salary" && part["currencyCode"].Text == "USD" && part["interval"].Text?.Contains("YEAR") == true
            select Pay.Of(part["minValue"].Whole, part["maxValue"].Whole)) ?? Pay.In(description);
        return new Posting(job.Needed("jobUrl"), job.Needed("title"))
        {
            Location = location, Workplace = Workplaces.In(job["workplaceType"].Text) ?? (job["isRemote"].IsTrue ? Workplace.Remote : Workplaces.In(location)),
            PayMin = pay?.Low, PayMax = pay?.High, Description = description, ApplyUrl = job["applyUrl"].Text, PostedAt = Day(job["publishedAt"].Text),
        };
    });

    /// <summary>The location with its country, because "Remote" or "HQ" alone doesn't say which.</summary>
    private static string? AshbyPlace(SiteData item)
    {
        var name = item["location"].Text;
        var country = item["address"]["postalAddress"]["addressCountry"].Text ?? item["address"]["addressCountry"].Text;
        return name is null || country is null || name.Contains(country, StringComparison.OrdinalIgnoreCase) ? name : $"{name}, {country}";
    }

    private static readonly string[] dayFormats = ["yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK", "yyyy-MM-dd"];

    /// <summary>A moment, or the start of a day, as these sites write it.</summary>
    public static DateTimeOffset? Day(string? text) =>
        DateTimeOffset.TryParseExact(text, dayFormats, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var day) ? day : null;
}
