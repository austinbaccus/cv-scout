using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace CVScout.Desktop;

/// <summary>The octagons of the look, and what is made of them.</summary>
internal static class Marks
{
    public static Polygon Octagon(double size, Brush fill, double cut = 0.2)
    {
        var (near, far) = (size * cut, size * (1 - cut));
        return new()
        {
            Width = size, Height = size, Fill = fill,
            Points = [new(near, 0), new(far, 0), new(size, near), new(size, far), new(far, size), new(near, size), new(0, far), new(0, near)],
        };
    }

    /// <summary>The app's own logo. Its name is always next to it.</summary>
    public static Image Logo(double size)
    {
        var picture = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage
        {
            DecodePixelType = Microsoft.UI.Xaml.Media.Imaging.DecodePixelType.Logical, DecodePixelWidth = (int)size, UriSource = new("ms-appx:///logo.png"),
        };
        var logo = new Image { Source = picture, Width = size, Height = size };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAccessibilityView(logo, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        return logo;
    }

    /// <summary>Five boxes, filled up to the rating: more orange is a better chance. All empty means nobody has rated it yet.</summary>
    public static FrameworkElement Fit(int fit, string? reason = null)
    {
        var label = fit == 0 ? "not rated yet" : $"{fit} of 5";
        return Track(5, cell => cell < fit ? Look.Brand : Look.CellEmpty).Named($"Fit: {label}")
            .Tip(fit == 0 ? "0: not rated yet" : reason is null ? label : $"{label}: {reason}");
    }

    /// <summary>One cell per stage, filled up to the furthest one. Orange while it's alive or won, gray once it's over.</summary>
    public static FrameworkElement Progress(Stage stage, Outcome outcome) =>
        Track(8, cell => cell > (int)stage ? Look.CellEmpty : IsAlive(outcome) ? Look.Brand : Look.CellOver).Named($"Got to: {stage.Label}").Tip(stage.Label);

    public static bool IsAlive(Outcome outcome) => outcome.IsActive || outcome == Outcome.Offer;

    private static StackPanel Track(int cells, Func<int, Brush> fill)
    {
        // Without a background, the gaps would have no tooltip.
        var track = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, Background = Look.Nothing, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Left };
        for (var cell = 0; cell < cells; cell++) track.Children.Add(Octagon(14, fill(cell)));
        return track;
    }

    /// <summary>How far a job is. It's orange when nothing more happens until the user does something, and says what that is when it's known.</summary>
    public static TextBlock Progress(JobProgress progress, Attention? attention = null) => Ui.Line(attention?.Label ?? progress.Label, progress.IsYours ? Look.BrandInk : Look.Muted);
}
