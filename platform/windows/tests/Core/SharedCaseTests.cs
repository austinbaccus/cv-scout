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
}
