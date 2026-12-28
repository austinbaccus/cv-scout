namespace CVScout.Tests.Core;

public class SharedCaseTests
{
    private sealed record CleanCase(string Given, string? Cleaned);
    private sealed record NameCase(string Url, string Name);
    private sealed record KindCase(string Url, SourceKind Kind);
    private sealed record Addresses(CleanCase[] Clean, NameCase[] Name, KindCase[] Kind);

    [Fact]
    public void AddressesAreCleaned()
    {
        var cases = Expect.Cases<Addresses>("addresses.json");
        Assert.All(cases.Clean, item => Assert.Equal(item.Cleaned, WebAddress.CleanOrNull(item.Given)));
        Assert.All(cases.Name, item => Assert.Equal(item.Name, WebAddress.Name(item.Url)));
        Assert.All(cases.Kind, item => Assert.Equal(item.Kind, WebAddress.Kind(item.Url)));
    }

    private sealed record SiteCase(string Url, string? Site);
    private sealed record Sites(SiteCase[] Cases);

    [Fact]
    public void SitesWithAccountsAreKnown() => Assert.All(Expect.Cases<Sites>("sites.json").Cases, item => Assert.Equal(item.Site, AccountSite.Of(item.Url)));

    private sealed record FingerprintCase(string Company, string Title, string? Location, string Fingerprint);
    private sealed record Fingerprints(FingerprintCase[] Fingerprint);

    [Fact]
    public void FingerprintsAreTheSame() => Assert.All(
        Expect.Cases<Fingerprints>("fingerprints.json").Fingerprint,
        item => Assert.Equal(item.Fingerprint, Fingerprint.Of(item.Company, item.Title, item.Location)));

    private sealed record StageCase(Stage Stage, Outcome Outcome, Stage? NewStage, Outcome? NewOutcome, string[]? Result);
    private sealed record Stages(StageCase[] Change);

    [Fact]
    public void StagesAndOutcomesFitTogether() => Assert.All(Expect.Cases<Stages>("stages.json").Change, item =>
    {
        string[]? result = null;
        try
        {
            var (stage, outcome) = Store.NextState(item.Stage, item.Outcome, item.NewStage, item.NewOutcome);
            result = [stage.Name(), outcome.Name()];
        }
        catch (Problem) { }
        Assert.Equal(item.Result, result);
    });

    private sealed record RepositoryCase(string Text, string[] Repositories);
    private sealed record Repositories(RepositoryCase[] Found);

    [Fact]
    public void RepositoriesAreFound() => Assert.All(
        Expect.Cases<Repositories>("repositories.json").Found, item => Assert.Equal(item.Repositories, LinkChecker.Repositories(item.Text)));

    private sealed record BlockerCase(string Blocker, Attention Kind);
    private sealed record Blockers(BlockerCase[] Kind);

    [Fact]
    public async Task BlockersAreSortedByTheirText()
    {
        using var app = new Installation();
        var job = app.Accepted();
        app.MakeResume(job);
        foreach (var item in Expect.Cases<Blockers>("blockers.json").Kind)
            Assert.Equal((item.Blocker, item.Kind), (item.Blocker, (await app.Store.SaveDraft(job, "https://a.com", [], blocker: item.Blocker)).Attention));
    }

    private sealed record ScreeningCase(Verdict?[] Verdicts, bool Overruled, JobProgress Progress, JobStage Stage);
    private sealed record Screenings(ScreeningCase[] Progress);

    [Fact]
    public void ScreeningsLeadToTheSamePlace() => Assert.All(Expect.Cases<Screenings>("screenings.json").Progress, item =>
    {
        using var app = new Installation();
        var job = app.Accepted();
        foreach (var verdict in item.Verdicts) app.MakeResume(job, verdict);
        if (item.Overruled) app.Store.OverruleScreening(job, app.Store.ResumeFor(job)!.Id);
        Assert.Equal((item.Progress, 1), (app.Progress(job), app.Store.JobsPerStage()[item.Stage]));
    });
}
