using System.Text.Json;
using CVScout.JobFinder;
using static CVScout.Tests.JobFinder.PretendWeb;

namespace CVScout.Tests.JobFinder;

/// <summary>The Workday and SmartRecruiters readers against pretend sites.</summary>
public class SearchedTests
{
    private const string Home = "https://acme.wd1.myworkdayjobs.com/Jobs";
    private const string Us = "United States of America";
    private static readonly Board board = new("workday", "acme.wd1/Jobs");

    private sealed record Listed(string Path, string Title, string Place = "Reno", string Country = Us);

    private static readonly Listed[] jobs =
    [
        new("/job/Reno/Software-Engineer_1", "Software Engineer"), new("/job/Pune/Software-Engineer_2", "Software Engineer", "2 Locations", "India"),
        new("/job/Reno/Welder_3", "Welder"),
    ];

    private sealed class Site
    {
        private readonly Listed[] jobs;
        private readonly bool hasCountryFilter;

        public Site(Listed[] jobs, bool hasCountryFilter = false) => (this.jobs, this.hasCountryFilter, Web) = (jobs, hasCountryFilter, new(Answer));

        public PretendWeb Web { get; }
        public List<string> Filters { get; } = [];
        public int Refusals { get; set; }

        /// <summary>The postings that were opened.</summary>
        public string[] Opened => [.. Web.Requests.Where(url => url.Contains("/job/")).Select(url => url.Split('/')[^1])];

        private WebAnswer Answer(HttpRequestMessage request)
        {
            if (Refusals > 0)
            {
                Refusals--;
                return new(429);
            }
            var path = request.RequestUri!.AbsolutePath["/wday/cxs/acme/Jobs".Length..];
            if (path != "/jobs")
            {
                if (jobs.FirstOrDefault(job => job.Path == path) is not { } job) return Json(new { errorCode = "S21" }, status: 404);
                return Json(new
                {
                    jobPostingInfo = new
                    {
                        title = job.Title, location = job.Place, startDate = "2026-12-01", country = new { descriptor = job.Country },
                        jobDescription = "<p>Build software for $150,000 - $180,000</p>",
                    },
                    hiringOrganization = new { name = "0100 Acme Inc." },
                });
            }
            using var asked = JsonDocument.Parse(request.Content!.ReadAsStream());
            Assert.Equal(20, asked.RootElement.GetProperty("limit").GetInt32());
            Filters.Add(string.Concat(asked.RootElement.GetProperty("appliedFacets").EnumerateObject().Select(filter => filter.Name)));
            var countries = new { facetParameter = "locationCountry", values = new[] { new { id = Workday.UsId } } };
            var facets = new[] { new { facetParameter = "locationMainGroup", values = new[] { countries } } };
            return Json(new
            {
                total = jobs.Length, facets = hasCountryFilter ? facets : [],
                jobPostings = jobs.Skip(asked.RootElement.GetProperty("offset").GetInt32()).Take(20)
                    .Select(job => new { title = job.Title, externalPath = job.Path, locationsText = job.Place, postedOn = "Posted 3 Days Ago" }),
            });
        }

        private SearchedSite Reader => Searched.Site(board, Web.Web, new(new PretendClock().Clock), DateTimeOffset.UtcNow);

        public Task<SearchResult> Read((string, bool)[]? saved = null, DateTimeOffset? oldest = null) =>
            Searched.Read(Reader, saved ?? [], Wanted.Filter, default, oldest);

        public Task<(int Matches, string? Company)> Peek() => Searched.Peek(Reader, Wanted.Filter, DateTimeOffset.UtcNow.AddDays(-60), default);
    }

    [Fact]
    public async Task OpensOnlyTitlesThatFit()
    {
        var site = new Site(jobs);
        var found = await site.Read();
        Assert.Empty(found.StillOpen);
        Assert.Equal(3, found.Listed);
        Assert.Equal(["Software-Engineer_1", "Software-Engineer_2"], site.Opened);
        var engineer = found.Postings[0];
        Assert.Equal(new($"{Home}/job/Reno/Software-Engineer_1", "Software Engineer")
        {
            Company = "Acme Inc.", Location = "Reno, United States of America", PayMin = 150_000, PayMax = 180_000,
            Description = "Build software for $150,000 - $180,000", ApplyUrl = $"{Home}/job/Reno/Software-Engineer_1/apply",
            PostedAt = new(2026, 12, 1, 0, 0, 0, TimeSpan.Zero),
        }, engineer);
        Assert.True(Wanted.Filter.Fits(engineer));
        Assert.False(Wanted.Filter.Fits(found.Postings[1]));
        Assert.Null(found.Postings[2].Description);
    }

    [Fact]
    public async Task UsesTheSitesCountryFilterWhenItHasOne()
    {
        var site = new Site(jobs, hasCountryFilter: true);
        await site.Read();
        Assert.Equal(["", "locationCountry", "locationCountry", "locationCountry"], site.Filters);
    }

    [Fact]
    public async Task SavedPostingsAreOnlyOpenedWhenTheSearchMissesThem()
    {
        var site = new Site([.. jobs, new("/job/Reno/Old_9", "Old")]);
        (string Url, bool Matters)[] saved =
        [
            ("https://acme.wd1.myworkdayjobs.com/en-US/jobs/job/Reno/Software-Engineer_1", true), ($"{Home}/job/Pune/Software-Engineer_2", false),
            ($"{Home}/job/Reno/Gone_7", true), ($"{Home}/job/Reno/Rejected-and-gone_8", false), ("https://acme.com/careers/5", true),
        ];
        var found = await site.Read(saved);
        Assert.Equal(["Welder", "Old"], found.Postings.Select(posting => posting.Title));
        Assert.Equal(["Gone_7"], site.Opened);
        Assert.Equal([saved[0].Url, saved[1].Url, saved[4].Url], found.StillOpen);
    }

    [Fact]
    public async Task OldPostingsStayUnopenedWhenThereIsALimit()
    {
        var site = new Site(jobs);
        await site.Read(oldest: DateTimeOffset.UtcNow.AddDays(-2));
        Assert.Empty(site.Opened);
    }

    [Fact]
    public async Task ABigCompanyIsReadAPartAtATime()
    {
        var site = new Site([.. Enumerable.Range(0, 14).Select(n => new Listed($"/job/Reno/Software-Engineer_{n}", "Software Engineer"))]);
        var first = await site.Read();
        var rest = await site.Read([.. first.Postings.Select(posting => (posting.Url, true))]);
        Assert.Equal((10, 10, 4), (first.Postings.Count, rest.StillOpen.Count, rest.Postings.Count));
        Assert.Equal((14, 14), (site.Opened.Length, site.Opened.Distinct().Count()));
    }

    [Fact]
    public async Task PeekNeedsAJobThatStillFitsWhenOpened()
    {
        Assert.Equal((2, "Acme Inc."), await new Site(jobs).Peek());
        Assert.Equal(0, (await new Site([jobs[1]]).Peek()).Matches);
    }

    [Fact]
    public async Task ASiteThatIsGoneDiffersFromOneThatIsDown()
    {
        async Task Refused(string words, WebAnswer answer) => await Wanted.Problem(words, () =>
            Searched.Read(Searched.Site(board, new PretendWeb(_ => answer).Web, new(new PretendClock().Clock), DateTimeOffset.UtcNow), [], Wanted.Filter, default));
        await Refused("has no site at", new(404));
        await Refused("error 500", new(500));
        await Refused("unexpected", new(200, "<html>"u8.ToArray()));
        await Refused("unexpected", Json(new { }));
        await Refused("too many", new(429));
        var problem = Assert.Throws<SiteProblem>(() => Searched.Site(new("workday", "acme"), Web.Live(), new(Clock.Real), DateTimeOffset.UtcNow));
        Assert.Contains("isn't a Workday site", problem.Message);
    }

    [Fact]
    public async Task TooManyRequestsIsTriedAgain() => Assert.Equal(3, (await new Site(jobs) { Refusals = 2 }.Read()).Listed);

    [Theory, InlineData("Posted Today", 0), InlineData("Posted Yesterday", 1), InlineData("Posted 5 Days Ago", 5), InlineData("Posted 30+ Days Ago", 31)]
    public void WorkdayDates(string text, int days)
    {
        var now = DateTimeOffset.UtcNow;
        Assert.Equal(now.AddDays(-days), Workday.Posted(text, now));
    }

    [Fact]
    public async Task ReadsSmartRecruiters()
    {
        object Job(object? advert = null) => new
        {
            id = "74400016", name = "Data Engineer ", company = new { name = "Acme" }, releasedDate = "2026-12-20T10:00:00.000Z",
            location = new { fullLocation = "Reno, NV, United States", hybrid = true }, applyUrl = "https://jobs.smartrecruiters.com/Acme/74400016-data",
            jobAd = new { sections = advert },
        };
        var web = new PretendWeb(request =>
        {
            if (request.RequestUri!.AbsolutePath == "/v1/companies/Acme/postings")
            {
                Assert.Contains("country=us", request.RequestUri.Query);
                return Json(new { totalFound = 1, content = new[] { Job() } });
            }
            Assert.Equal("/v1/companies/Acme/postings/74400016", request.RequestUri.AbsolutePath);
            return Json(Job(new
            {
                qualifications = new { title = "You", text = "<p>SQL</p>" }, jobDescription = new { title = "Job", text = "<p>Pipelines</p>" },
                videos = new { urls = Array.Empty<string>() },
            }));
        }).Web;
        var site = Searched.Site(new("smartrecruiters", "Acme"), web, new(new PretendClock().Clock), DateTimeOffset.UtcNow);
        var posting = Assert.Single((await Searched.Read(site, [], Wanted.Filter, default)).Postings);
        Assert.Equal(("https://jobs.smartrecruiters.com/Acme/74400016", "Data Engineer"), (posting.Url, posting.Title));
        Assert.Equal((Workplace.Hybrid, "Job\nPipelines\n\nYou\nSQL"), (posting.Workplace, posting.Description));
        Assert.NotNull(posting.PostedAt);
        const string saved = "https://jobs.smartrecruiters.com/Acme/74400016-data-engineer";
        var again = await Searched.Read(site, [(saved, true)], Wanted.Filter, default);
        Assert.Empty(again.Postings);
        Assert.Equal([saved], again.StillOpen);
    }

    // Pace

    [Fact]
    public async Task ThePaceSlowsWhenRefusedAndRecoversSlowly()
    {
        var clock = new PretendClock();
        var pace = new Pace(2, clock.Clock);
        pace.Refused();
        pace.Refused(); // On its way when the first one was refused.
        Assert.Equal(4, pace.Seconds);
        var before = clock.Seconds;
        await pace.Wait(default);
        Assert.Equal(before + Pace.Pause, clock.Seconds);
        for (var i = 0; i < 100; i++) pace.Allowed();
        Assert.InRange(pace.Seconds, 3.01, 3.99);
        for (var i = 0; i < 1000; i++) pace.Allowed();
        Assert.Equal(2, pace.Seconds);
    }

    [Fact]
    public void CompaniesOnOneServerShareAPace()
    {
        var paces = new Paces(Clock.Real);
        Assert.Same(paces.Workday("wd1"), paces.Workday("wd1"));
        Assert.NotSame(paces.Workday("wd1"), paces.Workday("wd5"));
    }

    [Fact]
    public async Task ARequestThatWaitsStaysBackWhenTheServerRefusesAnother()
    {
        var clock = new PretendClock();
        var pace = new Pace(10, clock.Clock);
        await pace.Wait(default);
        clock.OnSleep = pace.Refused;
        await pace.Wait(default);
        Assert.True(clock.Seconds >= pace.ClosedUntil);
    }
}
