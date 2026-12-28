using CVScout.JobFinder;

namespace CVScout.Tests.JobFinder;

/// <summary>The cases in shared/cases, which every version of CV Scout has to pass.</summary>
public class SharedCaseTests
{
    private sealed record Settings
    {
        public int? PayMin { get; init; }
        public Items<string>? Industries { get; init; }
        public Items<Workplace>? Workplaces { get; init; }
        public bool? PreferRemote { get; init; }
        public Items<string>? PreferredPlaces { get; init; }
        public bool? AnywhereInUs { get; init; }
        public Items<string>? JobTitles { get; init; }

        public Profile On(Profile profile) => profile with
        {
            PayMin = PayMin ?? profile.PayMin, Industries = Industries ?? profile.Industries, Workplaces = Workplaces ?? profile.Workplaces,
            PreferRemote = PreferRemote ?? profile.PreferRemote, PreferredPlaces = PreferredPlaces ?? profile.PreferredPlaces,
            AnywhereInUs = AnywhereInUs ?? profile.AnywhereInUs, JobTitles = JobTitles ?? profile.JobTitles,
        };
    }

    private sealed record JudgedCase(
        string Title, string? Location, Workplace? Workplace, int? PayMax, string? Description, string? Industry, Settings? Settings, string? Rejection,
        bool? Preferred, int? Score);
    private sealed record Judgments(Settings Settings, JudgedCase[] Judged);

    [Fact]
    public void JudgmentsAreTheSame()
    {
        var cases = Expect.Cases<Judgments>("filter.json");
        var usual = cases.Settings.On(Wanted.Profile);
        Assert.All(cases.Judged, item =>
        {
            var posting = new Posting("", item.Title)
            {
                Location = item.Location, Workplace = item.Workplace, PayMax = item.PayMax, Description = item.Description,
            };
            var judged = new Filter(item.Settings?.On(usual) ?? usual).Judged(posting, item.Industry);
            Assert.Equal((item.Rejection, item.Preferred, item.Score), (judged.Rejection, judged.Preferred, judged.Score));
        });
    }

    private sealed record TextCase(string Html, string Text);
    private sealed record PayCase(string Text, int[]? Range);
    private sealed record BoardCase(string Text, string[]? Board);
    private sealed record Pages(TextCase[] Text, PayCase[] Pay, BoardCase[] Board);
    private static readonly Pages pages = Expect.Cases<Pages>("postings.json");

    [Fact]
    public void PagesGiveTheSameText() => Assert.All(pages.Text, item => Assert.Equal(item.Text, Html.Text(item.Html)));

    [Fact]
    public void TextsStateTheSamePay() =>
        Assert.All(pages.Pay, item => Assert.Equal(item.Range, Pay.In(item.Text) is { } pay ? [pay.Low, pay.High] : null));

    [Fact]
    public void AddressesPointToTheSameBoards() =>
        Assert.All(pages.Board, item => Assert.Equal(item.Board, Feeds.BoardIn(item.Text) is { } board ? [board.Feed, board.Name] : null));
}
