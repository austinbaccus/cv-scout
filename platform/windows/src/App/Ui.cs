using System.Globalization;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;

namespace CVScout.Desktop;

/// <summary>The words that the pages are written in: text, rows, columns and buttons in the app's look.</summary>
internal static class Ui
{
    // Text

    public static TextBlock Text(string text, Brush? color = null, double size = 13, bool isBold = false) => new()
    {
        Text = text, FontFamily = Look.Mono, FontSize = size, LineHeight = Math.Round(size * 1.55), Foreground = color ?? Look.Ink,
        FontWeight = isBold ? FontWeights.SemiBold : FontWeights.Normal, TextWrapping = TextWrapping.WrapWholeWords, LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
    };

    /// <summary>Text that stays on one line. What doesn't fit is in its tooltip.</summary>
    public static TextBlock Line(string text, Brush? color = null, double size = 12, bool isBold = false)
    {
        var line = Text(text, color, size, isBold);
        (line.TextWrapping, line.TextTrimming, line.VerticalAlignment) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, VerticalAlignment.Center);
        // A tall line keeps its text at the top, so the room goes around it instead. The font itself is 1.16 times its size high.
        var room = Math.Max(0, (line.LineHeight - size * 1.16) / 2);
        (line.LineHeight, line.Padding) = (0, new(0, room, 0, room));
        line.IsTextTrimmedChanged += (_, _) => line.Tip(line.IsTextTrimmed ? text : null);
        return line;
    }

    /// <summary>Small text to be read as a sentence.</summary>
    public static TextBlock Note(string text) => Text(text, Look.Muted, 12);

    /// <summary>The one voice for labels: small, uppercase and spaced out.</summary>
    public static TextBlock Label(string text) => Capitals(text, Look.MutedSoft, 12);

    private static TextBlock Capitals(string text, Brush? color, double size)
    {
        var label = Line(text.ToUpper(CultureInfo.InvariantCulture), color, size);
        label.CharacterSpacing = 80;
        // Read out as words, and not letter by letter.
        return label.Named(text);
    }

    /// <summary>A heading in the dot-matrix face.</summary>
    public static TextBlock Heading(string text, double size = 20)
    {
        var heading = Text(text, size: size);
        (heading.FontFamily, heading.CharacterSpacing, heading.LineHeight) = (Look.Dots, 40, Math.Round(size * 1.2));
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level2);
        return heading;
    }

    public static TextBlock Selectable(this TextBlock text)
    {
        text.IsTextSelectionEnabled = true;
        return text;
    }

    // Placing. Parts that are null are left out.

    public static StackPanel Column(double gap, params ReadOnlySpan<UIElement?> parts) => Fill(new StackPanel { Spacing = gap }, parts);

    public static StackPanel Row(double gap, params ReadOnlySpan<UIElement?> parts) =>
        Fill(new StackPanel { Spacing = gap, Orientation = Orientation.Horizontal }, parts);

    /// <summary>Next to each other, and on below when there's no room left.</summary>
    public static FlowPanel Flow(params ReadOnlySpan<UIElement?> parts) => Fill(new FlowPanel(), parts);

    private static T Fill<T>(T panel, ReadOnlySpan<UIElement?> parts) where T : Panel
    {
        foreach (var part in parts)
        {
            if (part is not null) panel.Children.Add(part);
        }
        return panel;
    }

    /// <summary>Shows this instead of what was there.</summary>
    public static void Only(this Panel panel, UIElement? part)
    {
        panel.Children.Clear();
        if (part is not null) panel.Children.Add(part);
    }

    /// <summary>Next to each other. A width of "*" takes the room that's left, and "auto" what the part needs.</summary>
    public static Grid Across(double gap, params ReadOnlySpan<(string Width, UIElement? Part)> parts)
    {
        var grid = new Grid { ColumnSpacing = gap };
        foreach (var (width, part) in parts)
        {
            if (part is null) continue;
            Grid.SetColumn((FrameworkElement)part, grid.ColumnDefinitions.Count);
            grid.ColumnDefinitions.Add(new() { Width = Length(width) });
            grid.Children.Add(part);
        }
        return grid;
    }

    /// <summary>Below each other, with heights as the widths of <see cref="Across"/>.</summary>
    public static Grid Down(params ReadOnlySpan<(string Height, UIElement? Part)> parts)
    {
        var grid = new Grid();
        foreach (var (height, part) in parts)
        {
            if (part is null) continue;
            Grid.SetRow((FrameworkElement)part, grid.RowDefinitions.Count);
            grid.RowDefinitions.Add(new() { Height = Length(height) });
            grid.Children.Add(part);
        }
        return grid;
    }

    public static GridLength Length(string text) => text switch
    {
        "auto" => GridLength.Auto,
        [.. var share, '*'] => new(share == "" ? 1 : double.Parse(share, CultureInfo.InvariantCulture), GridUnitType.Star),
        _ => new(double.Parse(text, CultureInfo.InvariantCulture)),
    };

    /// <summary>A box with a thin line around it.</summary>
    public static Border Panel(UIElement content) => Box(content, Look.Hairline, 20, 8);

    public static Border Box(UIElement content, Brush line, double padding = 12, double corner = 6) => new()
    {
        Child = content, BorderBrush = line, BorderThickness = new(1), CornerRadius = new(corner), Padding = new(padding),
    };

    /// <summary>Something the user should notice.</summary>
    public static Border Banner(string text) => Box(Text(text, size: 12), Look.Brand);

    public static Rectangle Rule() => new() { Height = 1, Fill = Look.Hairline, HorizontalAlignment = HorizontalAlignment.Stretch };

    public static Rectangle UprightRule() => new() { Width = 1, Fill = Look.Hairline, VerticalAlignment = VerticalAlignment.Stretch };

    /// <summary>A page that scrolls.</summary>
    public static ScrollViewer Scrolling(UIElement content) => new()
    {
        Content = content, HorizontalScrollMode = ScrollMode.Disabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false,
    };

    // Buttons

    public enum Kind { Secondary, Primary, Danger }

    public static Button Button(string name, Action action, Kind kind = Kind.Secondary)
    {
        var button = Bare(Capitals(name, null, 12), name, action, kind == Kind.Primary ? Look.Hover.Fill : Look.Hover.Border);
        Paint(button, kind);
        (button.Height, button.Padding, button.CornerRadius, button.BorderThickness) = (35, new(12, 0, 12, 0), new(6), new(1));
        return button;
    }

    public static void Paint(Button button, Kind kind)
    {
        button.Template = Look.ButtonTemplate(kind == Kind.Primary ? Look.Hover.Fill : Look.Hover.Border);
        button.Background = kind == Kind.Primary ? Look.PrimaryFill : Look.Page;
        button.Foreground = kind switch { Kind.Primary => Look.PrimaryInk, Kind.Danger => Look.Danger, _ => Look.Ink };
        button.BorderBrush = kind switch { Kind.Primary => Look.PrimaryFill, Kind.Danger => Look.Danger, _ => Look.MutedSoft };
    }

    public static Button Small(string name, Action action)
    {
        var button = Bare(Line(name, null, 11), name, action, Look.Hover.Border);
        (button.Background, button.Foreground, button.BorderBrush) = (Look.Page, Look.Ink, Look.BorderSoft);
        (button.Height, button.Padding, button.CornerRadius, button.BorderThickness) = (25, new(8, 0, 8, 0), new(5), new(1));
        return button;
    }

    /// <summary>A button that looks like nothing but its content.</summary>
    public static Button Bare(UIElement content, string name, Action action, Look.Hover hover = Look.Hover.Text)
    {
        // Text takes the color of its button.
        if (content is TextBlock text) text.ClearValue(TextBlock.ForegroundProperty);
        var button = new Button
        {
            Content = content, Template = Look.ButtonTemplate(hover), Background = Look.Nothing, Foreground = Look.Muted, BorderThickness = new(0), Padding = new(0),
            MinWidth = 0, MinHeight = 0, HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center, UseSystemFocusVisuals = true, CornerRadius = new(6),
        };
        button.Click += (_, _) => action();
        return button.Named(name);
    }

    /// <summary>A small picture to press, with a tooltip.</summary>
    /// <param name="glyph">A character of Windows' icon font.</param>
    public static Button Icon(string glyph, string help, string name, Action action)
    {
        var button = Bare(new FontIcon { Glyph = glyph, FontFamily = Look.Icons, FontSize = 14 }, name, () =>
        {
            // The next row slides under the pointer after a decision, so the second half of a double click must not decide it too.
            if (!Native.IsSecondClick()) action();
        });
        (button.Width, button.Height) = (26, 26);
        return button.Tip(help);
    }

    /// <summary>Opens a page in the user's browser.</summary>
    public static Button Outside(string name, string address, Func<string, Action, Button>? make = null) =>
        (make ?? Small)(name, () => OpenPage(address)).Tip(address);

    // Addresses come from job sites, so nothing but a web page may be opened.
    public static Uri? WebLink(string address) => Uri.TryCreate(address, UriKind.Absolute, out var link) && link.Scheme is "http" or "https" ? link : null;

    public static void OpenPage(string address)
    {
        if (WebLink(address) is { } link) _ = Launcher.LaunchUriAsync(link);
    }

    // Details

    public static T Named<T>(this T element, string name) where T : FrameworkElement
    {
        AutomationProperties.SetName(element, name);
        return element;
    }

    public static T Tip<T>(this T element, string? text) where T : FrameworkElement
    {
        ToolTipService.SetToolTip(element, text);
        return element;
    }

    /// <summary>Leaves room around it.</summary>
    public static T Inset<T>(this T element, double left, double top, double right, double bottom) where T : FrameworkElement
    {
        element.Margin = new(left, top, right, bottom);
        return element;
    }

    public static T Inset<T>(this T element, double room) where T : FrameworkElement => element.Inset(room, room, room, room);

    public static T Wide<T>(this T element, double width) where T : FrameworkElement
    {
        element.Width = width;
        return element;
    }

    public static T AtMost<T>(this T element, double width) where T : FrameworkElement
    {
        (element.MaxWidth, element.HorizontalAlignment) = (width, HorizontalAlignment.Left);
        return element;
    }

    public static T To<T>(this T element, HorizontalAlignment side) where T : FrameworkElement
    {
        element.HorizontalAlignment = side;
        return element;
    }

    public static T Middle<T>(this T element) where T : FrameworkElement
    {
        element.VerticalAlignment = VerticalAlignment.Center;
        return element;
    }

    public static T Enabled<T>(this T control, bool isEnabled) where T : Control
    {
        control.IsEnabled = isEnabled;
        return control;
    }

    public static void Show(this UIElement element, bool isShown) => element.Visibility = isShown ? Visibility.Visible : Visibility.Collapsed;
}

/// <summary>Puts its parts next to each other, and goes on below when there's no room left.</summary>
internal sealed partial class FlowPanel : Panel
{
    private const double Gap = 8;

    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (var part in Children) part.Measure(availableSize);
        return Place(availableSize.Width, null);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        Place(finalSize.Width, (part, place) => part.Arrange(place));
        return finalSize;
    }

    private Size Place(double width, Action<UIElement, Rect>? arrange)
    {
        var (x, y, height, widest) = (0.0, 0.0, 0.0, 0.0);
        foreach (var part in Children)
        {
            var size = part.DesiredSize;
            if (size.Width == 0) continue;
            if (x > 0 && x + size.Width > width) (x, y, height) = (0, y + height + Gap, 0);
            arrange?.Invoke(part, new(x, y, size.Width, size.Height));
            widest = Math.Max(widest, x + size.Width);
            (x, height) = (x + size.Width + Gap, Math.Max(height, size.Height));
        }
        return new(widest, y + height);
    }
}
