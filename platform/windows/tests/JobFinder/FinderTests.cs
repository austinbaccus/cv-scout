using System.Collections.Concurrent;
using System.Net.Sockets;
using System.Text;
using CVScout.JobFinder;
using static CVScout.Tests.JobFinder.PretendWeb;

namespace CVScout.Tests.JobFinder;

/// <summary>The finder with real records and a pretend web.</summary>
public class FinderTests
{
    private sealed class Setting : IDisposable
    {
        private readonly Installation installation;

        public Setting(Func<HttpRequestMessage, WebAnswer> answer, string? companies = null, bool isSetUp = true)
        {
            installation = new(isSetUp);
            Store.ChangeProfile(_ => Wanted.Profile);
            // It won't search the web by itself.
            Store.AddCandidates([], searched: true);
            string? table = null;
            if (companies is not null) File.WriteAllText(table = Path.Combine(Folder, "companies.csv"), $"feed,board,name,industry\n{companies}");
            Web = new(answer);
            Finder = new(Store, table, TimeSpan.FromHours(6), Web.Web, Log.Enqueue, new PretendClock().Clock);
        }

        public Store Store => installation.Store;
        public string Folder => installation.Folder;
        public PretendWeb Web { get; }
        public Finder Finder { get; }
        public ConcurrentQueue<string> Log { get; } = new();
        public Source Source => Store.Sources()[0];

        public string[] Titles(JobList list = JobList.All) => [.. Store.Jobs(new(list)).Items.Select(job => job.Title).Order()];
        public Task<int> Read() => Finder.ReadSources(Finder.Kind.Quick);
        public void Dispose() => installation.Dispose();
    }

    private static object Lever(int n, string title, double daysOld = 1) => new
    {
        text = title, hostedUrl = $"https://jobs.lever.co/acme/{n}", categories = new { location = "Remote, US" }, descriptionPlain = "Text",
        createdAt = DateTimeOffset.UtcNow.AddDays(-daysOld).ToUnixTimeMilliseconds(),
    };

    private static WebAnswer OneJob(HttpRequestMessage request) => Json(new[] { Lever(1, "AI Engineer") });

    [Fact]
    public async Task ANewSourceIsDetectedReadAndSaved()
    {
        using var setting = new Setting(_ => Json(new[] { Lever(1, "AI Engineer"), Lever(2, "Staff Engineer") }));
        setting.Store.AddSource("https://jobs.lever.co/acme");
        Assert.Equal(1, await setting.Read());
        Assert.True(setting.Source is { Reader: SourceReader.Finder, Feed: "lever", Board: "acme", LastCheckedAt: not null, LastError: null, Listed: 2 });
        Assert.Equal(["AI Engineer"], setting.Titles(JobList.New));
        Assert.Equal(["Staff Engineer"], setting.Titles(JobList.Rejected));
        Assert.True(setting.Store.Jobs(new(JobList.New)).Items[0].Preferred);
        // Nothing is due any more, and the log names nobody.
        Assert.Equal(0, await setting.Read());
        Assert.Equal(["The finder read 1 site"], setting.Log);
    }

    [Fact]
    public async Task NothingIsReadBeforeTheUserSaidWhatTheyWant()
    {
        using var setting = new Setting(_ => Json(Array.Empty<int>()), isSetUp: false);
        setting.Store.AddSource("https://jobs.lever.co/acme");
        Assert.Equal(0, await setting.Read());
        Assert.Equal(0, await setting.Finder.LookForCompanies(Finder.Kind.Quick));
        Assert.Empty(setting.Web.Requests);
    }

    [Fact]
    public async Task ASiteWithoutAFeedIsLeftToAnAgent()
    {
        using var setting = new Setting(_ => new(200, "<p>Join us</p>"u8.ToArray()));
        setting.Store.AddSource("https://acme.com/careers");
        await setting.Read();
        Assert.True(setting.Source is { Reader: SourceReader.Agent, LastCheckedAt: null });
    }

    [Fact]
    public async Task ThePageTellsWhenTheAddressDoesNot()
    {
        var page = Encoding.UTF8.GetBytes("""<a href="https:\/\/jobs.ashbyhq.com\/acme\/1">Engineer</a>""");
        Task<Board?> Detect(WebAnswer answer) => Feeds.Detect("https://acme.com/careers", new PretendWeb(_ => answer).Web, default);
        Assert.Equal(new Board("ashby", "acme"), await Detect(new(200, page)));
        Assert.Null(await Detect(new(403, page)));
        Assert.Equal(new Board("lever", "acme"), await Detect(new(200, Url: new("https://jobs.lever.co/acme"))));
    }

    [Fact]
    public async Task ABrokenFeedIsReportedAndClosesNothing()
    {
        var isBroken = false;
        using var setting = new Setting(request => isBroken ? new(500) : OneJob(request));
        setting.Store.AddSource("https://jobs.lever.co/acme");
        await setting.Read();
        isBroken = true;
        setting.Store.RequestCheck();
        await setting.Read();
        Assert.Equal("The lever feed answered with error 500", setting.Source.LastError);
        Assert.Equal(["AI Engineer"], setting.Titles(JobList.New));
    }

    [Fact]
    public async Task WithoutInternetASourceStaysDue()
    {
        using var setting = new Setting(_ => throw new HttpRequestException(HttpRequestError.NameResolutionError, null, new SocketException((int)SocketError.TryAgain)));
        setting.Store.AddSource("https://acme.com/careers");
        await Assert.ThrowsAsync<Offline>(setting.Read);
        Assert.True(setting.Source is { Reader: SourceReader.Detect, LastError: null });
        Assert.Single(setting.Store.DueSources(SourceReader.Finder).Items);
    }

    [Fact]
    public async Task ASiteThatCannotBeReachedSaysWhy()
    {
        async Task Refused(string words, Exception error) =>
            await Wanted.Problem(words, () => Feeds.Read(new("lever", "acme"), new PretendWeb(_ => throw error).Web, default));
        await Refused("no site at this address", new HttpRequestException(HttpRequestError.NameResolutionError));
        await Refused("no safe connection", new HttpRequestException(HttpRequestError.SecureConnectionError));
        await Refused("Couldn't reach", new IOException());
        await Refused("too long", new TaskCanceledException());
    }

    [Fact]
    public async Task NothingIsSavedWhenOtherDataWasImportedMeanwhile()
    {
        Setting? own = null;
        using var setting = own = new Setting(request =>
        {
            var file = Path.Combine(own!.Folder, "all.cvscout");
            own.Store.ExportEverything(file);
            own.Store.ImportEverything(file);
            return OneJob(request);
        });
        setting.Store.AddSource("https://jobs.lever.co/acme");
        await setting.Read();
        Assert.Empty(setting.Titles());
        Assert.Null(setting.Source.LastCheckedAt);
    }

    [Fact]
    public async Task AWorkdaySourceWaitsForTheSlowLoop()
    {
        using var setting = new Setting(_ => new(404));
        setting.Store.AddSource("https://acme.wd1.myworkdayjobs.com/en-US/Jobs");
        Assert.Equal(0, await setting.Finder.ReadSources(Finder.Kind.Slow));
        Assert.Equal(1, await setting.Read());
        Assert.Equal("acme.wd1/Jobs", setting.Source.Board);
        Assert.Empty(setting.Web.Requests);
        Assert.Equal(0, await setting.Read());
        Assert.Equal(1, await setting.Finder.ReadSources(Finder.Kind.Slow));
        Assert.Contains("has no site", setting.Source.LastError);
    }

    [Fact]
    public async Task CompaniesNobodyAddedAreCheckedAndTheMatchingOnesAdded()
    {
        using var setting = new Setting(request => request.RequestUri!.Segments[^1] switch
        {
            "good" => Json(new[] { Lever(1, "AI Engineer"), Lever(2, "Chef") }),
            "old" => Json(new[] { Lever(3, "AI Engineer", daysOld: 60) }),
            "gone" => new(404),
            _ => new(500),
        }, companies: "lever,good,\"Good, Inc.\",\nlever,old,Old,\nlever,gone,Gone,\nlever,down,Down,\n");
        Assert.Equal(4, await setting.Finder.LookForCompanies(Finder.Kind.Quick));
        Assert.Equal(["Good, Inc."], setting.Store.Sources().Select(source => source.Name));
        Assert.True(setting.Source is { Imported: true, Url: "https://jobs.lever.co/good" });
        // They wait a month for their next turn.
        Assert.Equal(0, await setting.Finder.LookForCompanies(Finder.Kind.Quick));
        // What it reads from there is only kept when it matches.
        Assert.Equal(1, await setting.Read());
        Assert.Equal(["AI Engineer"], setting.Titles());
        Assert.Equal(2, setting.Source.Listed);
        Assert.DoesNotContain(setting.Log, line => line.Contains("Good"));
    }

    [Fact]
    public async Task ABoardThatRefusesIsTriedThreeTimes()
    {
        using var setting = new Setting(_ => new(429), companies: "smartrecruiters,Acme,Acme,\n");
        await setting.Finder.LookForCompanies(Finder.Kind.Quick);
        foreach (var expected in new[] { 1, 1, 1, 0 }) Assert.Equal(expected, await setting.Finder.LookForCompanies(Finder.Kind.Slow));
    }

    [Fact]
    public async Task ItStopsAtOnceWhenAsked()
    {
        using var setting = new Setting(OneJob);
        using var stop = new CancellationTokenSource();
        setting.Store.AddSource("https://jobs.lever.co/acme");
        var work = setting.Finder.Run(stop.Token);
        while (setting.Titles().Length == 0) await Task.Delay(5);
        await stop.CancelAsync();
        await work.WaitAsync(TimeSpan.FromSeconds(5));
    }

    [Theory]
    [InlineData("https://acme.com/jobs?page=2", 404, "https://acme.com/jobs?page=2&ashby_jid=1", "https://jobs.ashbyhq.com/acme/1/application?embed=js")]
    [InlineData("https://acme.com/jobs", 200, "https://jobs.ashbyhq.com/acme/1", null)]
    [InlineData("https://jobs.ashbyhq.com/acme", 404, "https://jobs.ashbyhq.com/acme/1", null)]
    public async Task JobsLinkToTheCompanysSiteWhenItsAshbyPagesAreOff(string site, int status, string url, string? apply)
    {
        Posting[] postings = [new("https://jobs.ashbyhq.com/acme/1", "Engineer")];
        var linked = await Feeds.LinkedToOwnSite(postings, new("ashby", "acme"), site, new PretendWeb(_ => new(status)).Web, default);
        Assert.Equal((url, apply), (linked[0].Url, linked[0].ApplyUrl));
    }

    [Fact]
    public async Task Greenhouse()
    {
        var job = new
        {
            id = 5, absolute_url = "https://acme.com/jobs?gh_jid=5", title = " AI Engineer ", company_name = "Acme", location = new { name = "Hybrid" },
            offices = new[] { new { name = "Austin, TX" }, new { name = "New York, NY" } },
            content = "&lt;p&gt;Build &amp;amp; ship.&lt;/p&gt;&lt;ul&gt;&lt;li&gt;Python&lt;/li&gt;&lt;/ul&gt;",
            metadata = new[] { new { name = "Location Type", value = new[] { "Remote" } } },
            pay_input_ranges = new[] { new { min_cents = 15_000_000, max_cents = 19_000_000, currency_type = "USD" } },
            first_published = "2026-12-01T10:00:00-05:00",
        };
        var found = await Feeds.Read(new("greenhouse", "acme"), new PretendWeb(_ => Json(new { jobs = new[] { job } })).Web, default);
        Assert.Equal([new("https://acme.com/jobs?gh_jid=5", "AI Engineer")
        {
            Company = "Acme", Location = "Hybrid: Austin, TX; New York, NY", Workplace = Workplace.Remote, PayMin = 150_000, PayMax = 190_000,
            Description = "Build & ship.\n• Python", ApplyUrl = "https://job-boards.greenhouse.io/acme/jobs/5",
            PostedAt = new(2026, 12, 1, 15, 0, 0, TimeSpan.Zero),
        }], found);
    }

    [Fact]
    public async Task AshbyAddsTheCountryAndSkipsUnlisted()
    {
        object Job(bool isListed) => new
        {
            title = "Engineer", jobUrl = "https://jobs.ashbyhq.com/acme/1", location = "HQ", isListed,
            address = new { postalAddress = new { addressCountry = "Germany" } }, publishedAt = "2026-11-05T02:20:02.702+00:00",
        };
        var web = new PretendWeb(_ => Json(new { jobs = new[] { Job(true), Job(false) } })).Web;
        var posting = Assert.Single(await Feeds.Read(new("ashby", "acme"), web, default));
        Assert.Equal("HQ, Germany", posting.Location);
        Assert.NotNull(posting.PostedAt);
    }

    [Fact]
    public Task AMissingBoardGivesAReadableError() =>
        Wanted.Problem("Lever has no board called “nope”", () => Feeds.Read(new("lever", "nope"), new PretendWeb(_ => new(404)).Web, default));
}
