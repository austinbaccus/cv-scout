using System.Diagnostics;
using static CVScout.Tests.Installation;

namespace CVScout.Tests.Core;

public sealed class JobTests : IDisposable
{
    private readonly Installation app = new();
    private Store Store => app.Store;

    public void Dispose() => app.Dispose();

    private static DateTimeOffset Date(string text) => PostgresText.Time($"{text} 00:00:00+00")!.Value;
    private long Acme() => Store.AddSource("https://jobs.lever.co/acme").Id;

    [Fact]
    public void CollectingTwiceAddsNothingAndClosesWhatIsGone()
    {
        var source = Acme();
        Posting[] first = [Posting(1), Posting(2), Posting(3, title: "Staff Engineer", rejection: "Too senior")];
        var counts = Store.SavePostings(first, source, complete: true);
        Assert.Equal((3, 2), (counts.Added, counts.ToReview));
        counts = Store.SavePostings(first[1..], source, complete: true);
        Assert.Equal((0, 2, 1), (counts.Added, counts.Updated, counts.Closed));
        Assert.Equal([2], app.Queue());
        Store.SavePostings(first, source, complete: true);
        Assert.Equal([2, 1], app.Queue());
    }

    [Fact]
    public void BadAddressesAreCountedAndTheSourceNamesTheCompany()
    {
        var good = Posting(1, company: null, preferred: true) with { Url = "https://jobs.lever.co/acme/1?utm_source=x" };
        var counts = Store.SavePostings([good, good with { Url = "javascript:alert(1)" }], Acme(), complete: true);
        Assert.Equal((1, 1), (counts.ToReview, counts.Invalid));
        var job = Assert.Single(Store.Jobs(new(JobList.New)).Items);
        Assert.Equal(("Acme", "https://jobs.lever.co/acme/1", true, "Acme"), (job.Company, job.Url, job.Preferred, job.SourceName));
    }

    [Fact]
    public void TheSameJobAtTwoAddressesIsSavedOnce()
    {
        Store.SavePostings([Posting(1)]);
        Assert.Equal(1, Store.SavePostings([Posting(9, title: "Software Engineer 2", company: "Acme, Inc.")]).Duplicates);
    }

    [Fact]
    public void ARefreshNeverOverridesADecision()
    {
        Posting[] both = [Posting(1), Posting(2, title: "Chef", rejection: "Not a software title")];
        Store.SavePostings(both);
        Store.Judge(1, false, Decider.User, "No");
        Store.Judge(2, true, Decider.User);
        Store.SavePostings(both);
        Assert.Equal("No", Store.Job(1).Reason);
        var chef = Store.Job(2);
        Assert.Equal((JobStatus.Accepted, "Do it"), (chef.Status, chef.Description));
        Expect.Refused("already decided", () => Store.Judge(1, true, Decider.Agent, "Better", 1));
    }

    [Fact]
    public void RankThenPreferredPlacesComeFirst()
    {
        Store.SavePostings([Posting(1), Posting(2, preferred: true), Posting(3)]);
        foreach (var (id, rank) in new[] { (1, 2), (2, 2), (3, 1) }) Store.Judge(id, true, Decider.Agent, rank: rank);
        Assert.Equal([3, 2, 1], app.Queue(JobList.Accepted));
    }

    [Theory]
    // Jobs that don't state something come last both ways.
    [InlineData(JobSort.Title, new[] { 2, 1, 3 }, new[] { 3, 1, 2 })]
    [InlineData(JobSort.Location, new[] { 3, 1, 2 }, new[] { 1, 3, 2 })]
    [InlineData(JobSort.Pay, new[] { 1, 3, 2 }, new[] { 1, 3, 2 })]
    [InlineData(JobSort.Company, new[] { 1, 3, 2 }, new[] { 2, 3, 1 })]
    [InlineData(JobSort.Workplace, new[] { 1, 3, 2 }, new[] { 3, 1, 2 })]
    [InlineData(JobSort.Posted, new[] { 1, 3, 2 }, new[] { 3, 1, 2 })]
    public void SortingByAnyColumn(JobSort sort, int[] up, int[] down)
    {
        Store.SavePostings(
        [
            Posting(1, "backend engineer", "acme", "Miami, FL", Workplace.Hybrid, 100_000, 300_000, postedAt: Date("2026-12-01")),
            Posting(2, "AI Engineer", "Zeta", null),
            Posting(3, "Web Engineer", "Beta", "Austin, TX or remote", null, 150_000, 200_000, postedAt: Date("2026-12-05")),
        ]);
        var query = new JobQuery(JobList.New) { Sort = sort };
        Assert.Equal(up, app.Queue(query));
        Assert.Equal(down, app.Queue(query with { Descending = true }));
    }

    [Fact]
    public void FilteringByRemote()
    {
        Store.SavePostings(
        [
            Posting(1, company: "A", workplace: Workplace.Remote), Posting(2, company: "B", location: "Remote, US"),
            Posting(3, company: "C", location: "Remote or Seattle, WA", workplace: Workplace.Hybrid), Posting(4, company: "D"),
            Posting(5, company: "E", location: null),
        ]);
        Assert.Equal([1, 2], app.Queue(new JobQuery(JobList.New) { Remote = true }).Order());
        Assert.Equal([3, 4, 5], app.Queue(new JobQuery(JobList.New) { Remote = false }).Order());
    }

    [Theory]
    [InlineData("acme seattle", 1)]
    [InlineData("%", 0)]
    [InlineData("ärzt", 1)]
    [InlineData("ÄRZT klin", 1)]
    public void SearchTreatsWildcardsAsTextAndIgnoresCaseInEveryLanguage(string words, int total)
    {
        Store.SavePostings([Posting(1), Posting(2, title: "Ärztin", company: "Klinik")]);
        Assert.Equal(total, Store.Jobs(new(JobList.All) { Search = words }).Total);
    }

    [Fact]
    public void AddingAJobByHand()
    {
        Assert.Equal(JobStatus.Accepted, Store.AddJob("https://x.com/1", "Chief Tinkerer", "X").Status);
        Expect.Refused("already saved", () => Store.AddJob("https://x.com/1/", "Chief Tinkerer", "X"));
        Expect.Refused("another address", () => Store.AddJob("https://x.com/2", "Chief tinkerer", "X Inc."));
        Expect.Refused("title", () => Store.AddJob("https://x.com/3", " ", "X"));
        Assert.Equal(["https://x.com/1?utm_source=a"], Store.KnownUrls(["https://x.com/1?utm_source=a", "https://x.com/9", "nonsense"]));
    }

    [Fact]
    public void OnlyTwelveJobsPerCompanyAreInPlay()
    {
        Store.SavePostings([.. Enumerable.Range(1, 15).Select(n => Posting(n, company: n == 1 ? "ACME" : "Acme", score: n)), Posting(99, company: "Zeta", score: 0)]);
        Assert.Equal([.. Enumerable.Range(4, 12).Reverse(), 99], app.Queue());
        Assert.Equal([3, 2, 1], app.Queue(JobList.Held));
        Assert.Equal(new JobStats(ToApply: 0, ToReview: 13, Held: 3, FoundThisWeek: 16, Read: 16), Store.Stats().Jobs);
        // A rejected job makes room, and an accepted one keeps its place, also after applying.
        Store.Judge(app.Id(15), false, Decider.Agent, "No");
        Assert.Equal([.. Enumerable.Range(3, 12).Reverse(), 99], app.Queue());
        Store.Judge(app.Id(14), true, Decider.Agent, "Yes", 1);
        Assert.Equal([.. Enumerable.Range(3, 11).Reverse(), 99], app.Queue());
        var application = Store.AddApplication(app.Id(14));
        Assert.Equal([.. Enumerable.Range(3, 11).Reverse(), 99], app.Queue());
        Store.ChangeApplication(application.Id, appliedAt: Date("2026-01-01"));
        Assert.Equal([.. Enumerable.Range(2, 12).Reverse(), 99], app.Queue());
    }

    [Fact]
    public void TheQueueWeighsScorePlaceAndAge()
    {
        var (old, now) = (DateTimeOffset.UtcNow.AddYears(-1), DateTimeOffset.UtcNow);
        Store.SavePostings(
        [
            Posting(1, company: "A", postedAt: old, score: 3), Posting(2, company: "B", postedAt: now, score: 2),
            Posting(3, company: "C", postedAt: old, preferred: true, score: 2), Posting(4, company: "D", postedAt: now, preferred: true, score: 2),
        ]);
        Assert.Equal([4, 2, 3, 1], app.Queue());
    }

    [Fact]
    public void PostingsThatWereNotOpenedAgainStayOpen()
    {
        var source = Acme();
        Store.SavePostings([Posting(1), Posting(2)], source, complete: true);
        Assert.All(Store.SavedPostings(source), saved => Assert.True(saved is { Open: true, Status: JobStatus.New }));
        Assert.Equal(1, Store.SavePostings([], source, complete: true, stillOpen: [Posting(1).Url]).Closed);
        Assert.Equal([1], app.Queue());
        Store.SavePostings([], source, complete: true, stillOpen: [Posting(2).Url]);
        Assert.Equal([2], app.Queue());
    }

    [Fact]
    public void Rating()
    {
        var (first, second) = (app.Accepted(1), app.Accepted(2));
        Assert.Equal([second, first], app.Needing(AgentStep.Rate));
        Assert.Equal(4, Store.Rate(first, 4, Decider.Agent, "Wants Rust").Fit);
        Assert.Equal([second], app.Needing(AgentStep.Rate));
        Store.Rate(second, 2, Decider.User);
        Expect.Refused("already rated", () => Store.Rate(second, 5, Decider.Agent));
        Expect.Refused("1 to 5", () => Store.Rate(second, 6, Decider.User));
        var query = new JobQuery { Sort = JobSort.Fit };
        Assert.Equal([2, 1], app.Queue(query));
        Assert.Equal([1], app.Queue(query with { MinFit = 3 }));
        // Reading the posting again, or moving the job to another list, keeps its rating.
        Store.SavePostings([Posting(1, description: "New text")]);
        Store.Judge(first, false, Decider.User);
        Assert.Equal(4, Store.Job(first).Fit);
    }

    [Fact]
    public async Task EveryJobIsInOneCircle()
    {
        JobStage[] Circles(int n) => [.. Enum.GetValues<JobStage>().Where(stage => app.Queue(new JobQuery(JobList.All) { Stage = stage }).Contains(n))];
        void In(JobStage stage, int n = 1) => Assert.Equal([stage], Circles(n));
        string Counts()
        {
            var counts = Store.JobsPerStage();
            return string.Join(", ", Enum.GetValues<JobStage>().Where(stage => counts[stage] > 0).Select(stage => $"{stage} {counts[stage]}"));
        }
        var source = Acme();
        Store.SavePostings([Posting(1), Posting(2, rejection: "Outside the US"), Posting(3), Posting(4)], source, complete: true);
        In(JobStage.Found);
        In(JobStage.NotInterested, 2);
        var job = app.Id(1);
        Store.Rate(job, 2, Decider.Agent);
        In(JobStage.BadFit);
        Store.Rate(job, 3, Decider.Agent);
        In(JobStage.Rated);
        // A job that was picked stays where it is until it has a resume.
        Store.Judge(job, true, Decider.User);
        In(JobStage.Rated);
        app.MakeResume(job, null);
        In(JobStage.ResumeMade);
        app.Screen(job, Verdict.Improve);
        In(JobStage.ResumeNeedsWork);
        app.MakeResume(job);
        In(JobStage.Screened);
        Store.SendBackResume(job, "Shorter");
        In(JobStage.ResumeNeedsWork);
        app.MakeResume(job);
        await app.Prepare(job, null, Notice);
        In(JobStage.NeedsAttention);
        var draft = await app.Prepare(job);
        In(JobStage.ToApprove);
        Store.Approve([new(draft)]);
        In(JobStage.Approved);
        Assert.Equal("Found 2, NotInterested 1, Approved 1", Counts());
        // Sending it stopped halfway, so the user has to check.
        Store.StartSubmission(job);
        In(JobStage.Approved);
        app.Wait(TimeSpan.FromMinutes(31));
        In(JobStage.NeedsAttention);

        var application = Store.AddApplication(job).Id;
        In(JobStage.Applied);
        Store.ChangeApplication(application, outcome: Outcome.Withdrawn);
        In(JobStage.Withdrawn);
        Store.ChangeApplication(application, outcome: Outcome.NoInterview);
        In(JobStage.NoInterview);
        Store.ChangeApplication(application, stage: Stage.PhoneScreen, outcome: Outcome.Interviewing);
        In(JobStage.Interview);
        Store.ChangeApplication(application, outcome: Outcome.Offer);
        In(JobStage.Offer);
        Store.ChangeApplication(application, outcome: Outcome.NoOffer);
        In(JobStage.NoOffer);
        // Taken down before anything was decided. An application stays.
        Store.SavePostings([Posting(4)], source, complete: true);
        In(JobStage.NotInterested, 3);
        In(JobStage.NoOffer);
        Assert.Equal("Found 1, NotInterested 2, NoOffer 1", Counts());
    }

    [Fact]
    public void ItStaysFastWithManyJobs()
    {
        Store.SavePostings(Enumerable.Range(1, 20_000).Select(n => Posting(n, title: $"Engineer {n}", company: $"Company {n % 3000}", score: n % 5)));
        var time = Stopwatch.StartNew();
        Store.Jobs(new(JobList.New));
        Store.JobsPerStage();
        Store.Stats();
        Assert.True(time.Elapsed < TimeSpan.FromSeconds(3), $"{time.Elapsed}");
    }
}
