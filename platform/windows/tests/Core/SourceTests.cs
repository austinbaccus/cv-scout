using static CVScout.Tests.Installation;

namespace CVScout.Tests.Core;

public sealed class SourceTests : IDisposable
{
    private readonly Installation app = new();
    private Store Store => app.Store;

    public void Dispose() => app.Dispose();

    private Source Acme() => Store.AddSource("https://jobs.lever.co/acme");
    private Source ReadAcme() => Acme() is var source ? Store.SetReader(source.Id, source.Url, "lever", "acme") : source;
    private string[] Due(SourceReader reader = SourceReader.Finder, int hours = 6) =>
        [.. Store.DueSources(reader, TimeSpan.FromHours(hours)).Items.Select(source => source.Name)];
    private string[] Boards(string feed = "lever") => [.. Store.DueCandidates([feed]).Items.Select(candidate => candidate.Board)];
    private long Candidate(string board) => Store.DueCandidates(["lever"]).Items.First(candidate => candidate.Board == board).Id;

    [Fact]
    public void CanBeAddedChangedAndRemoved()
    {
        var source = Store.AddSource("www.ford.com/jobs");
        Assert.Equal(("Ford", SourceReader.Detect, "https://www.ford.com/jobs"), (source.Name, source.Reader, source.Url));
        Expect.Refused("already on the list", () => Store.AddSource("https://www.ford.com/jobs/"));
        Expect.Refused("Not a web address", () => Store.AddSource("javascript:alert(1)"));

        var changed = Store.ChangeSource(source.Id, new() { Name = "Ford Motor", Url = "https://jobs.lever.co/ford", Enabled = false });
        Assert.Equal(("Ford Motor", SourceReader.Detect, false), (changed.Name, changed.Reader, changed.Enabled));
        Expect.Refused("paused", () => Store.RequestCheck(source.Id));
        Assert.Equal(SourceReader.Agent, Store.ChangeSource(source.Id, new() { Reader = SourceReader.Agent }).Reader);
        Acme();
        Expect.Refused("already on the list", () => Store.ChangeSource(source.Id, new() { Url = "https://jobs.lever.co/acme" }));

        Store.RemoveSource(source.Id);
        Assert.Equal(["Acme"], Store.Sources().Select(other => other.Name));
        Expect.Refused("No such source", () => Store.RemoveSource(source.Id));
        Expect.Refused("No such source", () => Store.RequestCheck(source.Id));
    }

    [Fact]
    public void TheListIsSortedAndFiltered()
    {
        var acme = ReadAcme();
        var ford = Store.AddSource("https://www.ford.com/jobs", "ford", industry: "Cars");
        var zoe = Store.AddSource("https://zoe.com/jobs", "Zoë", SourceKind.Board, "Art");
        Store.SetReader(zoe.Id, zoe.Url, null, null);
        Store.FinishCheck(acme.Id);
        var all = Store.Sources();
        string Names(SourceColumn column, bool turned = false)
        {
            var order = new SourceOrder(column);
            return string.Join(' ', all.Order(turned ? order.Clicked(column) : order).Select(source => source.Name));
        }
        Assert.Equal(("Acme ford Zoë", "Zoë ford Acme"), (Names(SourceColumn.Name), Names(SourceColumn.Name, turned: true)));
        Assert.Equal(("Zoë ford Acme", "ford Zoë Acme"), (Names(SourceColumn.Industry), Names(SourceColumn.Industry, turned: true)));
        Assert.Equal(("Acme ford Zoë", "Acme ford Zoë"), (Names(SourceColumn.Checked), Names(SourceColumn.Checked, turned: true)));
        Assert.Equal(("Acme ford Zoë", "Zoë ford Acme"), (Names(SourceColumn.Kind), Names(SourceColumn.ReadBy)));
        Assert.Equal(["Lever feed", "Finding out", "AI agent"], all.Order(new SourceOrder(SourceColumn.Name)).Select(source => source.ReadBy));
        Assert.Equal([false, true, false], all.Order(new SourceOrder(SourceColumn.Name)).Select(source => source.AwaitsFinder));
        Assert.Equal("ford.com/jobs", ford.ShortUrl);

        Assert.Equal(["ford"], new SourceFilter(" FORD.com ").Of(all).Select(source => source.Name));
        var filter = new SourceFilter(ReadBy: "AI agent");
        Assert.Equal(["Zoë"], filter.Of(all).Select(source => source.Name));
        Assert.Equal(filter, (filter with { Industry = "gone" }).Without(all));
    }

    [Fact]
    public void TheFinderDecidesWhoReadsASource()
    {
        var source = Acme();
        Assert.Equal(["Acme"], Due());
        Assert.Empty(Due(SourceReader.Agent));
        Expect.Refused("changed", () => Store.SetReader(source.Id, "https://old.com", "lever", "acme"));
        Expect.Refused("both", () => Store.SetReader(source.Id, source.Url, "lever", null));
        Assert.Equal(SourceReader.Finder, Store.SetReader(source.Id, source.Url, "lever", "acme").Reader);
        Store.FinishCheck(source.Id, "Down");
        Assert.Equal("Down", Store.Sources()[0].LastError);
        Assert.Empty(Due());
        Assert.Equal([new SourceTrouble("Acme", "Down")], Store.FinderProgress().Problems);
        Store.RequestCheck(source.Id);
        Assert.Equal(["Acme"], Due());

        Store.ChangeSource(source.Id, new() { Reader = SourceReader.Detect });
        Assert.Equal(SourceReader.Agent, Store.SetReader(source.Id, source.Url, null, null).Reader);
        Assert.Empty(Due());
        Assert.Equal(["Acme"], Due(SourceReader.Agent));
    }

    [Fact]
    public void DueSourcesFollowTheInterval()
    {
        Store.FinishCheck(ReadAcme().Id);
        app.Wait(TimeSpan.FromHours(7));
        Assert.Equal(["Acme"], Due(hours: 6));
        Assert.Empty(Due(hours: 8));
        Assert.Empty(Due(hours: 0));
    }

    [Fact]
    public void NothingIsSearchedBeforeTheSetUp()
    {
        using var app = new Installation(isSetUp: false);
        app.Store.AddSource("https://jobs.lever.co/acme");
        app.Store.AddCandidates([new("lever", "zeta")]);
        (int, int) Work() => (app.Store.DueSources(SourceReader.Finder).Items.Count, app.Store.DueCandidates(["lever"]).Items.Count);
        Assert.Equal((0, 0), Work());
        app.Store.SaveDocument(PersonalDocument.RelevantJobs, "# Nursing");
        Assert.Equal((1, 1), Work());
    }

    [Fact]
    public void ACompanyWithAMatchBecomesASource()
    {
        Assert.Equal(["space"], Store.ChangeProfile(profile => profile with { Industries = [" Space ", "space", ""] }).Industries);
        Assert.Equal(4, Store.AddCandidates(
            [new("lever", "Acme", "Acme Inc."), new("lever", "zeta"), new("lever", "orbit", Industry: "space"), new("lever", "dead"), new("lever", "ZETA")]));
        Assert.Equal(0, Store.AddCandidates([new("lever", "zeta", "Zeta")], searched: true));
        var totals = Store.CandidateTotals();
        Assert.Equal((4, 4, 0), (totals.Known, totals.Unchecked, totals.Added));
        Assert.NotNull(totals.LastSearchAt);
        Assert.Equal("orbit", Boards()[0]);
        Assert.Empty(Boards("ashby"));

        Source? Check(string board, int matches = 0, bool gone = false) =>
            Store.FinishCandidate(Candidate(board), $"https://jobs.lever.co/{board}", matches, gone: gone);
        var acme = Check("Acme", matches: 2)!;
        Assert.Equal(("Acme Inc.", true, SourceReader.Finder, "Acme", null), (acme.Name, acme.Imported, acme.Reader, acme.Board, acme.Industry));
        Assert.Null(Check("zeta"));
        Assert.Null(Check("dead", gone: true));
        Assert.Equal("Orbit", Check("orbit")?.Name);
        Assert.Empty(Boards());

        // One without a match is looked at again after a month. One that the user removed doesn't come back.
        Store.RemoveSource(acme.Id);
        app.Wait(TimeSpan.FromDays(31));
        Assert.Equal(["zeta"], Boards());
    }

    [Fact]
    public void OnlyTheIndustriesSomeoneLikesAreFavored()
    {
        Store.AddCandidates([new("lever", "plain"), new("lever", "orbit", Industry: "space")]);
        Assert.Equal(["plain", "orbit"], Boards());
        Store.ChangeProfile(profile => profile with { Industries = ["space"] });
        Assert.Equal(["orbit", "plain"], Boards());
        Store.ChangeProfile(profile => profile with { Industries = ["healthcare"] });
        Assert.Null(Store.FinishCandidate(Candidate("orbit"), "https://jobs.lever.co/orbit", 0));
        // It was just looked at, but not for the titles that are wanted now.
        Assert.Equal(["plain"], Boards());
        Store.ChangeProfile(profile => profile with { JobTitles = ["Nurse"] });
        Assert.Equal(["orbit", "plain"], Boards().Order());
        Store.ChangeProfile(profile => profile with { FindCompanies = false });
        Assert.Empty(Boards());
    }

    [Fact]
    public void AKnownSourceOnlyGainsTheIndustry()
    {
        var source = ReadAcme();
        Store.AddCandidates([new("lever", "ACME", Industry: "defense")]);
        Assert.Null(Store.FinishCandidate(Candidate("ACME"), "https://jobs.lever.co/ACME", 1));
        var now = Assert.Single(Store.Sources());
        Assert.Equal(("defense", false), (now.Industry, now.Imported));
        Assert.Null(Store.ChangeSource(source.Id, new() { Industry = "" }).Industry);
    }

    private Source Imported()
    {
        Store.AddCandidates([new("lever", "acme")]);
        return Store.FinishCandidate(Candidate("acme"), "https://jobs.lever.co/acme", 1)!;
    }

    [Fact]
    public void ImportedSitesKeepOnlyWhatMatters()
    {
        var source = Imported().Id;
        var (now, old) = (DateTimeOffset.UtcNow, DateTimeOffset.UtcNow.AddDays(-40));
        var counts = Store.SavePostings(
        [
            Posting(1, postedAt: now), Posting(2, postedAt: old), Posting(3, description: null, rejection: "Not a software title"),
            Posting(4, rejection: "Outside the US"), Posting(5),
        ], source, complete: true, listed: 5);
        Assert.Equal((3, 2), (counts.Added, counts.Skipped));
        Assert.Equal(5, Store.Source(source).Listed);
        // A saved job that gets old, or stops fitting, is still updated.
        counts = Store.SavePostings([Posting(1, postedAt: old), Posting(5, description: null, rejection: "Pays too little")], source, complete: true);
        Assert.Equal((2, 1), (counts.Updated, counts.Closed));
        Assert.Equal([1], app.Queue());
    }

    [Fact]
    public void ImportedSitesAreReadLessOftenAndPauseWhenGone()
    {
        var source = Imported().Id;
        Store.FinishCheck(source);
        app.Wait(TimeSpan.FromHours(7));
        Assert.Empty(Due());
        app.Wait(TimeSpan.FromHours(18));
        Assert.Equal(["Acme"], Due());
        Store.FinishCheck(source, "No such board", gone: true);
        Assert.False(Store.Source(source).Enabled);
    }

    [Fact]
    public void OnlyChangesThatMatterToTheFinderStartIt()
    {
        Store.FinishCheck(ReadAcme().Id);
        Store.ChangeProfile(profile => profile with { Notes = "x", DesiredSalary = 1 });
        Assert.Empty(Due());
        Store.ChangeProfile(profile => profile with { PayMin = 1 });
        Assert.Equal(["Acme"], Due());
    }

    [Fact]
    public void Searching()
    {
        Store.AddSource("https://a.com", "Zeta Bank", industry: "Finance");
        Store.AddSource("https://b.com", "beta");
        Assert.Equal(["beta", "Zeta Bank"], Store.Sources().Select(source => source.Name));
        Assert.Equal(["Zeta Bank"], Store.SearchSources("FINANCE").Items.Select(source => source.Name));
        Assert.Equal((2, 1), Store.SearchSources(limit: 1) is var (total, items) ? (total, items.Count) : default);
    }
}
