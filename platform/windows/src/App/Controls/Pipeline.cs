using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace CVScout.Desktop;

/// <summary>
/// The way of a job from being found to getting an offer: a circle for each stage, with how many jobs are there now, and lines to the stages
/// that can come after it. A straight line is progress, one that goes up ends there, and one that goes down needs more work.
/// </summary>
internal sealed partial class Pipeline : Grid
{
    /// <summary>How far down each circle is.</summary>
    private const double Progress = 0.5, DeadEnd = 0, NeedsWork = 1;

    /// <summary>How far two circles of a column are from each other, as a share of the height.</summary>
    private const double Apart = 0.5;

    /// <summary>How much of a column a circle can take, which leaves room for a line to the next one.</summary>
    private const double LargestShare = 0.62;

    private const double Gap = 5, Margins = 10, Thickness = 1.5, LetterWidth = 5.9;

    /// <summary>
    /// What fits between two circles: a name on three lines, or one on a line with a command on two. The names that are longer than that with
    /// their command have no circle below them.
    /// </summary>
    private const double NameHeight = 45, LongestLabel = 56, LineHeight = 13;

    private static readonly (JobStage From, JobStage To)[] lines =
    [
        (JobStage.Found, JobStage.Rated), (JobStage.Found, JobStage.NotInterested), (JobStage.Rated, JobStage.ResumeMade), (JobStage.Rated, JobStage.BadFit),
        (JobStage.ResumeMade, JobStage.Screened), (JobStage.ResumeMade, JobStage.ResumeNeedsWork), (JobStage.Screened, JobStage.ToApprove),
        (JobStage.ToApprove, JobStage.Approved), (JobStage.ToApprove, JobStage.NeedsAttention),
        (JobStage.Approved, JobStage.Applied), (JobStage.Applied, JobStage.Interview),
        (JobStage.Applied, JobStage.NoInterview), (JobStage.Applied, JobStage.Withdrawn), (JobStage.Interview, JobStage.Offer), (JobStage.Interview, JobStage.NoOffer),
    ];

    private readonly Action<JobStage> pick;
    private readonly Canvas picture = new();
    private readonly Dictionary<JobStage, (Button Circle, TextBlock Number)> circles = [];
    private StageCounts? counts;
    private JobStage? open;
    private bool hadWithdrawn;

    public Pipeline(Action<JobStage> pick)
    {
        this.pick = pick;
        Children.Add(picture);
        SizeChanged += (_, _) => Draw();
        this.Named("Jobs by stage");
    }

    /// <summary>Jobs that the user withdrew get a column of their own, once there are any.</summary>
    private bool HasWithdrawn => open == JobStage.Withdrawn || counts?[JobStage.Withdrawn] > 0;

    public void Show(StageCounts shown)
    {
        counts = shown;
        if (HasWithdrawn != hadWithdrawn) Draw();
        else ShowNumbers();
    }

    public void Mark(JobStage? stage)
    {
        open = stage;
        Draw();
    }

    private void ShowNumbers()
    {
        foreach (var (stage, (circle, number)) in circles)
        {
            var count = counts?[stage] ?? 0;
            number.Text = counts is null ? "" : count.Short();
            circle.Named($"{stage.Label}, {count.Of("job")}{(stage == open ? ", open" : "")}").Tip($"{stage.Meaning}: {count.Of("job")}");
        }
    }

    /// <summary>Where the middle of each circle is: its column, and how far down it is. The jobs that nobody has found yet are in column 0.</summary>
    private IEnumerable<(JobStage Stage, int Column, double Down)> Places()
    {
        var interview = HasWithdrawn ? 9 : 8;
        yield return (JobStage.Found, 1, Progress);
        yield return (JobStage.NotInterested, 2, DeadEnd);
        yield return (JobStage.Rated, 2, Progress);
        yield return (JobStage.BadFit, 3, DeadEnd);
        yield return (JobStage.ResumeMade, 3, Progress);
        yield return (JobStage.ResumeNeedsWork, 4, NeedsWork);
        yield return (JobStage.Screened, 4, Progress);
        yield return (JobStage.ToApprove, 5, Progress);
        yield return (JobStage.NeedsAttention, 6, NeedsWork);
        yield return (JobStage.Approved, 6, Progress);
        yield return (JobStage.Applied, 7, Progress);
        yield return (JobStage.NoInterview, 8, DeadEnd);
        if (HasWithdrawn) yield return (JobStage.Withdrawn, 9, DeadEnd);
        yield return (JobStage.Interview, interview, Progress);
        yield return (JobStage.NoOffer, interview + 1, DeadEnd);
        yield return (JobStage.Offer, interview + 1, Progress);
    }

    private void Draw()
    {
        picture.Children.Clear();
        circles.Clear();
        hadWithdrawn = HasWithdrawn;
        if (ActualWidth < 200 || ActualHeight < 100) return;

        var height = Math.Min(ActualHeight, 620);
        var columns = hadWithdrawn ? 10 : 9;
        // The largest that leaves room for the name between two circles of a column, and for a line between two columns.
        var name = Gap + NameHeight;
        // The lowest circle can have a name and a command that take two lines each.
        var label = Gap + LongestLabel;
        var room = Apart * (height - label - 2 * Margins) - name - 2;
        var wide = ActualWidth - 2 * Margins;
        var size = Math.Round(Math.Min(Math.Clamp(room / (1 + Apart), 30, 96), wide * LargestShare / (columns + LargestShare)));
        // Half of the outer circles, or of the names under them, sticks out on each side. In a very large window the circles stay close
        // enough to be seen as one picture.
        var width = Math.Min(wide - Math.Max(size, 76), 1400);
        var column = width / columns;
        var span = height - size - label - 2 * Margins;
        var (left, top) = ((ActualWidth - width) / 2, (ActualHeight - span - label) / 2);

        var middles = Places().ToDictionary(place => place.Stage, place => new Point(left + place.Column * column, top + place.Down * span));
        var unfound = new Point(left, top + Progress * span);

        var paths = new PathGeometry();
        foreach (var (from, to) in lines.Where(line => middles.ContainsKey(line.From) && middles.ContainsKey(line.To)).Select(line => (middles[line.From], middles[line.To])).Prepend((unfound, middles[JobStage.Found])))
        {
            var (start, end) = (new Point(from.X + size / 2, from.Y), new Point(to.X - size / 2, to.Y));
            // A line that passes a column stays level until it's past the circle there.
            var bend = Math.Max(start.X, to.X - column + size / 2);
            var halfway = (bend + end.X) / 2;
            paths.Figures.Add(new()
            {
                StartPoint = start, IsFilled = false,
                Segments = { new LineSegment { Point = new(bend, start.Y) }, new BezierSegment { Point1 = new(halfway, start.Y), Point2 = new(halfway, end.Y), Point3 = end } },
            });
        }
        picture.Children.Add(new Microsoft.UI.Xaml.Shapes.Path { Data = paths, Stroke = Look.MutedSoft, StrokeThickness = Thickness });

        // There is no list to open, so it's no button.
        var question = Ui.Heading("?", size * 0.36).To(HorizontalAlignment.Center).Middle();
        question.Foreground = Look.MutedSoft;
        AutomationProperties.SetHeadingLevel(question, AutomationHeadingLevel.None);
        Place(new Grid
        {
            Width = size, Height = size, Background = Look.Nothing,
            Children = { new Ellipse { Stroke = Look.MutedSoft, StrokeThickness = Thickness, StrokeDashArray = [2.7, 2.7] }, question.Named("Jobs not found yet") },
        }.Tip("Jobs that are out there, and not found yet"), unfound, size);
        Label("Jobs not found", "/cv-find-jobs", isOpen: false, unfound, size, column);

        foreach (var (stage, middle) in middles)
        {
            Circle(stage, middle, size);
            Label(stage.Label, stage.Command, stage == open, middle, size, column);
        }
        ShowNumbers();
    }

    private void Circle(JobStage stage, Point middle, double size)
    {
        var isOpen = stage == open;
        var number = Ui.Line("", size: Math.Round(size * 0.36));
        (number.FontFamily, number.Padding) = (Look.Dots, new(0));
        var circle = Ui.Bare(number, stage.Label, () => pick(stage), isOpen ? Look.Hover.Border : Look.Hover.Circle);
        (circle.Width, circle.Height, circle.CornerRadius, circle.BorderThickness) = (size, size, new(size / 2), new(Thickness));
        (circle.Background, circle.BorderBrush, circle.Foreground) = isOpen ? (Look.Brand, Look.Brand, Look.OnBrand) : (Look.Page, Look.BorderStrong, Look.Ink);
        circles[stage] = (circle, number);
        Place(circle, middle, size);
    }

    private void Place(FrameworkElement part, Point middle, double size)
    {
        Canvas.SetLeft(part, middle.X - size / 2);
        Canvas.SetTop(part, middle.Y - size / 2);
        picture.Children.Add(part);
    }

    private void Label(string name, string? command, bool isOpen, Point middle, double size, double column)
    {
        // On short lines, to fit under a circle.
        var parts = name == JobStage.ToApprove.Label ? "Applications\nready for\napproval" : name.Length > 9 ? Broken(name, ' ') : name;
        var words = Small(parts.ToUpperInvariant(), isOpen ? Look.Ink : Look.Muted);
        words.CharacterSpacing = 50;
        // The circle says it already.
        AutomationProperties.SetAccessibilityView(words, AccessibilityView.Raw);
        TextBlock? next = null;
        if (command is not null)
        {
            next = Small(command.Length * LetterWidth <= column - 6 ? command : Broken(command, '-'), Look.BrandInk).Named(command);
            next.Tip($"Type {command} in Claude to move these jobs on");
        }
        var label = Ui.Column(3, words, next);
        // In a small window a line can pass right behind it, and two names can come close, but nothing is cut off.
        (label.Background, label.HorizontalAlignment) = (Look.Page, HorizontalAlignment.Center);
        var room = new Grid { Width = column + 40, Children = { label } };
        Canvas.SetLeft(room, middle.X - room.Width / 2);
        Canvas.SetTop(room, middle.Y + size / 2 + Gap);
        picture.Children.Add(room);
    }

    private static TextBlock Small(string text, Brush color)
    {
        var small = Ui.Text(text, color, 10);
        (small.TextAlignment, small.HorizontalAlignment, small.LineHeight) = (TextAlignment.Center, HorizontalAlignment.Center, LineHeight);
        return small;
    }

    /// <summary>What comes after the last space or dash goes on a line of its own.</summary>
    private static string Broken(string text, char at) => text.LastIndexOf(at) is >= 0 and var place
        ? $"{text[..(at == ' ' ? place : place + 1)]}\n{text[(place + 1)..]}" : text;
}
