namespace CVScout.Tests.Core;

public sealed class BrowserTests : IDisposable
{
    private readonly Installation app = new();
    private readonly JobBrowser browser = new();

    public BrowserTests()
    {
        app.Store.SavePostings(Enumerable.Range(1, 7).Select(n =>
            new Posting($"https://a.com/{n}", $"Job {n}") { Company = $"Company {n}", PostedAt = DateTimeOffset.UtcNow.AddDays(-n) }));
        browser.Open(JobStage.Found);
        browser.Fit(3);
        Load();
    }

    public void Dispose() => app.Dispose();

    private void Load()
    {
        browser.Show(app.Store.Jobs(browser.Query));
        browser.Show(app.Store.Jobs(browser.Query));
    }

    private void Decide(Job job)
    {
        browser.Leave(job.Id);
        app.Store.Judge(job.Id, false, Decider.User);
        Load();
    }

    /// <summary>The numbers of the jobs on the page, and of the open one.</summary>
    private (string Shown, string? Open) Now => (string.Concat(browser.Jobs!.Select(job => job.Title[4..])), browser.Current?.Title[4..]);

    [Fact]
    public void SteppingGoesOnToTheNextPageAndBack()
    {
        Assert.Equal(("123", "1"), Now);
        Assert.Equal(3, browser.PageCount);
        browser.Step(-1);
        Assert.Equal("1", Now.Open);
        browser.Step(1);
        browser.Step(1);
        Assert.Equal(("123", "3"), Now);
        browser.Step(1);
        // Until the page is here, more steps do nothing.
        browser.Step(1);
        Load();
        Assert.Equal(("456", "4"), Now);
        browser.Step(-1);
        Load();
        Assert.Equal(("123", "3"), Now);
        browser.TurnPage(-1);
        Assert.Equal(0, browser.PageNumber);
        for (var i = 0; i < 3; i++) browser.TurnPage(1);
        Load();
        Assert.Equal(("7", "7"), Now);
        Assert.Equal(2, browser.PageNumber);
        browser.Step(1);
        Assert.Equal("7", Now.Open);
    }

    [Fact]
    public void TheFilterForWhatTheUserHasToDoStaysInItsCircle()
    {
        browser.Open(JobStage.NeedsAttention);
        browser.Attention = Attention.Questions;
        Assert.Equal(Attention.Questions, browser.Query.Attention);
        browser.Open(JobStage.Found);
        Assert.Null(browser.Query.Attention);
    }

    [Fact]
    public void TheNextJobOpensAfterADecision()
    {
        browser.Step(1);
        Decide(browser.Current!);
        Assert.Equal(("134", "3"), Now);
        // Deciding on another row leaves the open one open.
        Decide(browser.Jobs![0]);
        Assert.Equal(("345", "3"), Now);
        // The last row makes way for the one that slides in.
        browser.Step(1);
        browser.Step(1);
        Decide(browser.Current!);
        Assert.Equal(("346", "6"), Now);
        // The last page empties out.
        browser.TurnPage(1);
        Load();
        Assert.Equal("7", Now.Shown);
        Decide(browser.Current!);
        Assert.Equal("346", Now.Shown);
        for (var i = 0; i < 3; i++) Decide(browser.Current!);
        Assert.Equal(("", null), Now);
    }

    [Fact]
    public void SortingSearchingAndOtherListsStartFromTheTop()
    {
        browser.TurnPage(1);
        browser.SortBy(JobSort.Posted);
        Assert.Equal((0, JobSort.Posted, true), (browser.PageNumber, browser.Sort, browser.IsDescending));
        browser.SortBy(JobSort.Posted);
        Assert.False(browser.IsDescending);
        browser.SortBy(JobSort.Posted);
        Assert.Equal(JobSort.Best, browser.Sort);
        browser.SortBy(JobSort.Title);
        Assert.False(browser.IsDescending);
        browser.Search = "company 7";
        Load();
        Assert.Equal("7", Now.Shown);
        browser.Search = "";
        browser.NarrowTo(JobList.Held);
        Load();
        Assert.Equal("", Now.Shown);
        browser.Open(JobStage.Found);
        Assert.Null(browser.Jobs);
        Load();
        Assert.Equal((JobList.All, 7), (browser.List, browser.Total));
        browser.SortBy(JobSort.Progress);
        browser.Open(JobStage.ResumeMade);
        Assert.Equal(JobSort.Progress, browser.Sort);
        browser.Open(JobStage.NotInterested);
        Assert.Equal(JobSort.Best, browser.Sort);
    }

    [Fact]
    public void AWindowOfAnotherSizeStaysAtTheSameJobs()
    {
        browser.TurnPage(1);
        browser.Fit(2);
        Load();
        Assert.Contains("4", Now.Shown);
    }

    [Theory]
    [InlineData(0, "0"), InlineData(9_999, "9999"), InlineData(13_240, "13K"), InlineData(1_240_000, "1.2M")]
    public void NumbersFitInACircle(int number, string text) => Assert.Equal(text, number.Short());

    [Fact]
    public void PlacesAndPay()
    {
        static Job Job(string? location, Workplace? workplace, int? low = null, int? high = null) => new()
        {
            Id = 1, Url = "", Title = "T", Company = "C", Location = location, Workplace = workplace, PayMin = low, PayMax = high,
        };
        Assert.Equal("Reno, NV · Hybrid", Job("Reno, NV", Workplace.Hybrid).Place);
        Assert.Equal("Remote, US", Job("Remote, US", Workplace.Remote).Place);
        Assert.Equal("Location not stated", Job(null, null).Place);
        Assert.Equal("On-site", Job(null, Workplace.Onsite).Place);
        Assert.Equal("Remote", Job("Remote, US", null).WorkMode);
        Assert.Null(Job("Reno", null).WorkMode);
        Assert.Equal("$120k–$150k", Job(null, null, 119_600, 150_000).Pay);
        Assert.Equal("$90k", Job(null, null, null, 90_000).Pay);
        Assert.Null(Job(null, null).Pay);
        Assert.True(Job("Reno, NV", null).Matches("reno  c"));
        Assert.False(Job("Reno, NV", null).Matches("reno x"));
    }
}
