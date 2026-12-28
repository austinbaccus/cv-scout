using System.Globalization;
using Microsoft.UI.Xaml.Shapes;

namespace CVScout.Desktop;

internal sealed partial class StatsPage : Grid
{
    private sealed record Shown(Stats Stats, Items<Application> Furthest)
    {
        // Outcomes is a dictionary, which records don't look into. What it counts is in the rest, but for how it ended.
        public bool Equals(Shown? other) => other is not null && Furthest == other.Furthest && Stats.Outcomes.SequenceEqual(other.Stats.Outcomes)
            && Stats with { Outcomes = other.Stats.Outcomes } == other.Stats;

        public override int GetHashCode() => Stats.Applications;
    }

    public StatsPage(AppModel app)
    {
        var problem = new ProblemBox();
        var parts = Ui.Column(24);
        var page = Ui.Column(24, problem, parts).Inset(24);
        page.MaxWidth = 1440;
        Children.Add(Ui.Scrolling(page));
        _ = new Live<Shown>(this, app,
            () => db => new(app.Store.Stats(db, TimeZoneInfo.Local),
                app.Store.Applications(db, ApplicationList.All).Where(application => application.Stage != Stage.Applied)
                    .OrderByDescending(application => application.Stage).Take(6).ToItems()),
            shown =>
            {
                parts.Children.Clear();
                foreach (var part in Parts(shown.Stats, shown.Furthest)) parts.Children.Add(part);
            }, problem);
    }

    private static IEnumerable<UIElement> Parts(Stats stats, Items<Application> furthest)
    {
        yield return Ui.Across(16,
            ("*", Tile("Applications", stats.Applications, $"{stats.ApplicationsThisWeek.Grouped()} in the last 7 days")),
            ("*", Tile("Waiting", stats.Outcomes[Outcome.NoResponse], "No response yet")),
            ("*", Tile("Interviews", stats.Interviews, stats.Applications == 0 ? null
                : $"{((double)stats.Interviews / stats.Applications).ToString("0%", CultureInfo.InvariantCulture)} of applications")),
            ("*", Tile("Interviewing", stats.Outcomes[Outcome.Interviewing])),
            ("*", Tile("Offers", stats.Outcomes[Outcome.Offer])));
        yield return Ui.Across(24, ("*", Reached(stats)), ("*", FurthestRuns(furthest)));
        yield return Ui.Panel(Ui.Column(20, Ui.Heading("Applications per day"), new ActivityGrid(stats.PerDay, stats.Today)));
        yield return Ui.Panel(Ui.Column(20, Ui.Heading("Job finder"), Facts(
            ("Ready to apply to", stats.Jobs.ToApply.Grouped()), ("Waiting for review", stats.Jobs.ToReview.Grouped()),
            ("Matches found in 7 days", stats.Jobs.FoundThisWeek.Grouped()), ("Postings read in total", stats.Jobs.Read.Grouped()),
            ("Sources turned on", $"{stats.Sources.Enabled.Grouped()} of {stats.Sources.Total.Grouped()}"),
            ("Sources with a problem", stats.Sources.Failing.Grouped()))));
    }

    private static Border Tile(string label, int value, string? note = null)
    {
        var number = Ui.Heading(value.Grouped(), 44);
        number.Foreground = Look.Brand;
        return Ui.Panel(Ui.Column(12, Ui.Label(label), number, note is null ? null : Ui.Note(note)));
    }

    /// <summary>Small facts next to each other, each with its name above it.</summary>
    public static Grid Facts(params ReadOnlySpan<(string Name, string Value)> facts)
    {
        var parts = new List<(string, UIElement?)>();
        foreach (var (name, value) in facts)
        {
            var fact = Ui.Down(("*", Ui.Text(name, Look.Muted, 12)), ("auto", Ui.Text(value, size: 18)));
            fact.RowSpacing = 8;
            parts.Add(("*", fact));
        }
        return Ui.Across(16, [.. parts]);
    }

    private static Border Reached(Stats stats)
    {
        var bars = Ui.Column(9);
        foreach (var (stage, count) in stats.Reached)
        {
            var share = stats.Applications == 0 ? 0 : (double)count / stats.Applications;
            var lane = new Grid { Height = 12, BorderBrush = Look.BorderSoft, BorderThickness = new(1, 0, 0, 0), Background = Look.Nothing };
            lane.ColumnDefinitions.Add(new() { Width = new(share, GridUnitType.Star) });
            lane.ColumnDefinitions.Add(new() { Width = new(1 - share, GridUnitType.Star) });
            lane.Children.Add(new Border { Background = Look.Brand, CornerRadius = new(0, 4, 4, 0) });
            bars.Children.Add(Ui.Across(12, ("110", Ui.Line(stage.Label, Look.Ink)), ("*", lane.Middle()), ("40", Ui.Line(count.Grouped(), Look.Ink, 13).To(HorizontalAlignment.Right)))
                .Tip($"{count} of {stats.Applications} got to {stage.Label.ToLowerInvariant()} or further"));
        }
        return Ui.Panel(Ui.Column(20, Ui.Heading("How far they got"), bars, Ui.Note("Each bar counts the applications that got at least that far.")));
    }

    private static Border FurthestRuns(Items<Application> applications)
    {
        var runs = Ui.Column(14);
        foreach (var application in applications)
        {
            var name = Ui.Line(application.Company, Look.Ink, 13, isBold: true);
            name.MaxWidth = 200;
            runs.Children.Add(Ui.Column(5,
                Ui.Across(12, ("auto", name), ("*", Ui.Line(application.Title, Look.Muted)), ("auto", Marks.Progress(application.Stage, application.Outcome))),
                Ui.Label($"{application.Stage.Label} · {application.Outcome.Label}")));
        }
        return Ui.Panel(Ui.Column(20, Ui.Heading("Furthest runs"),
            applications.Count == 0 ? Ui.Note("The applications that get past the first step show up here.") : runs));
    }
}

/// <summary>Applications per day over the past year, with a column for each week.</summary>
internal sealed partial class ActivityGrid : Grid
{
    private const int Weeks = 53;
    private const double Gap = 3;

    /// <param name="today">A date such as 2026-12-25. Everything is counted in whole days, so time zones don't matter here.</param>
    public ActivityGrid(Items<DayCount> days, string today)
    {
        var counts = days.ToDictionary(day => day.Date, day => day.Count);
        var most = counts.Values.DefaultIfEmpty().Max();
        var last = DateOnly.ParseExact(today, "yyyy-MM-dd", CultureInfo.InvariantCulture);
        var start = last.AddDays(-(int)last.DayOfWeek - 7 * (Weeks - 1));

        var cells = new Grid { ColumnSpacing = Gap, RowSpacing = Gap };
        cells.RowDefinitions.Add(new() { Height = new(14) });
        for (var day = 0; day < 7; day++) cells.RowDefinitions.Add(new());
        for (var week = 0; week < Weeks; week++)
        {
            cells.ColumnDefinitions.Add(new() { Width = new(1, GridUnitType.Star) });
            var monday = start.AddDays(7 * week);
            // The name of a month that just began would stick out on the right.
            if ((week == 0 || monday.AddDays(-7).Month != monday.Month) && week < Weeks - 2)
            {
                var month = Ui.Text(monday.ToString("MMM", CultureInfo.InvariantCulture), Look.Muted, 10);
                month.TextWrapping = TextWrapping.NoWrap;
                Place(cells, month, week, 0);
                SetColumnSpan(month, 3);
            }
            for (var day = 0; day < 7 && monday.AddDays(day) <= last; day++)
            {
                var date = monday.AddDays(day).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                var count = counts.GetValueOrDefault(date);
                Place(cells, Cell(Level(count, most)).Tip($"{count.Of("application")} on {date}"), week, day + 1);
            }
        }
        // The cells stay square.
        cells.SizeChanged += (_, size) =>
        {
            var side = (size.NewSize.Width - Gap * (Weeks - 1)) / Weeks;
            foreach (var row in cells.RowDefinitions.Skip(1)) row.Height = new(Math.Max(1, side));
        };

        var legend = Ui.Row(Gap, Ui.Text("Less", Look.Muted, 10)).To(HorizontalAlignment.Right);
        foreach (var level in Enumerable.Range(0, 5))
        {
            var cell = Cell(level).Wide(10).Middle();
            cell.Height = 10;
            legend.Children.Add(cell);
        }
        legend.Children.Add(Ui.Text("More", Look.Muted, 10));
        Children.Add(Ui.Column(6, cells, legend));
        this.Named("Applications per day over the past year");
    }

    private static int Level(int count, int most) => count == 0 ? 0 : (int)Math.Ceiling(4.0 * count / most);

    private static Rectangle Cell(int level) => new() { Fill = Look.Activity[level], RadiusX = 2, RadiusY = 2 };

    private static void Place(Grid grid, FrameworkElement part, int column, int row)
    {
        SetColumn(part, column);
        SetRow(part, row);
        grid.Children.Add(part);
    }
}
