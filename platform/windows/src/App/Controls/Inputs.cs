using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace CVScout.Desktop;

/// <summary>A field to type in, as tall as a button.</summary>
internal static class Fields
{
    public static TextBox Text(string name, string text = "", Action<string>? changed = null, string hint = "") => Hear(new TextBox
    {
        Text = text, PlaceholderText = hint, Height = 35, FontFamily = Look.Mono, FontSize = 13, IsSpellCheckEnabled = false,
        VerticalContentAlignment = VerticalAlignment.Center,
    }.Named(name), changed);

    /// <summary>Text of a few lines.</summary>
    public static TextBox Box(string name, string text = "", Action<string>? changed = null, int lines = 2, int most = 8) => Hear(new TextBox
    {
        // WinUI only knows \r.
        Text = text.ReplaceLineEndings("\r"), AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, FontFamily = Look.Mono, FontSize = 13,
        MinHeight = 18 + 18 * lines, MaxHeight = 18 + 18 * most, IsSpellCheckEnabled = false,
    }.Named(name), changed);

    private static TextBox Hear(TextBox field, Action<string>? changed)
    {
        ScrollViewer.SetVerticalScrollBarVisibility(field, ScrollBarVisibility.Auto);
        if (changed is not null) field.TextChanged += (_, _) => changed(field.Typed());
        return field;
    }

    /// <summary>What the user typed, with the ends of lines that everything else uses.</summary>
    public static string Typed(this TextBox field) => field.Text.ReplaceLineEndings("\n");

    /// <summary>A field or a menu under its label.</summary>
    public static StackPanel Labeled(string label, UIElement field) => Ui.Column(6, Ui.Label(label), field);

    public static StackPanel Labeled(string label, string text = "", Action<string>? changed = null) => Labeled(label, Text(label, text, changed));

    public static CheckBox Check(string name, bool isOn, Action<bool> changed)
    {
        var check = new CheckBox { Content = Ui.Text(name), IsChecked = isOn, MinWidth = 0, Padding = new(8, 6, 0, 0) };
        check.Click += (_, _) => changed(check.IsChecked == true);
        return check.Named(name);
    }

    /// <summary>Does something when Enter is pressed in the field.</summary>
    public static T OnEnter<T>(this T field, Action action) where T : UIElement
    {
        field.KeyDown += (_, press) =>
        {
            if (press.Key != VirtualKey.Enter) return;
            press.Handled = true;
            action();
        };
        return field;
    }

    public static T OnKey<T>(this T element, VirtualKey key, VirtualKeyModifiers with, Action action) where T : UIElement
    {
        var shortcut = new KeyboardAccelerator { Key = key, Modifiers = with };
        shortcut.Invoked += (_, press) =>
        {
            press.Handled = true;
            action();
        };
        element.KeyboardAccelerators.Add(shortcut);
        // Without this, WinUI shows the shortcut in a tooltip over the whole page.
        element.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        return element;
    }
}

/// <summary>The search of a page. Ctrl+F goes to it, as in other apps.</summary>
internal sealed partial class SearchBox : Grid
{
    private readonly TextBox field;

    /// <param name="done">When the user presses Enter or Escape, and wants the keys to go to the page again.</param>
    public SearchBox(string text, Action<string> changed, Action done)
    {
        var clear = Ui.Icon("\uE711", "Clear the search", "Clear the search", () => field!.Text = "");
        clear.Show(text != "");
        field = Fields.Text("Search", text, typed =>
        {
            clear.Show(typed != "");
            changed(typed);
        }, hint: "Search");
        field.Padding = new(34, 8, 34, 6);
        field.KeyDown += (_, press) =>
        {
            if (press.Key is not (VirtualKey.Enter or VirtualKey.Escape)) return;
            press.Handled = true;
            if (press.Key == VirtualKey.Escape) field.Text = "";
            done();
        };
        Children.Add(field);
        Children.Add(new FontIcon
        {
            Glyph = "\uE721", FontFamily = Look.Icons, FontSize = 14, Foreground = Look.MutedSoft, IsHitTestVisible = false,
            HorizontalAlignment = HorizontalAlignment.Left, Margin = new(11, 0, 0, 0),
        });
        Children.Add(clear.To(HorizontalAlignment.Right).Inset(0, 0, 5, 0));
        this.OnKey(VirtualKey.F, VirtualKeyModifiers.Control, () =>
        {
            field.Focus(FocusState.Keyboard);
            field.SelectAll();
        });
    }
}

/// <summary>A button that opens a menu to choose one of a few things from.</summary>
internal sealed partial class Picker<T> : ContentControl
{
    private readonly string name;
    private readonly Action<T> changed;
    private readonly TextBlock shown = Ui.Line("");
    private readonly Button button;
    private Items<(T Value, string Name)> choices;

    public T Choice { get; private set; }

    public Picker(string name, T choice, IEnumerable<(T Value, string Name)> choices, Action<T> changed)
    {
        (this.name, this.changed, this.choices, Choice) = (name, changed, choices.ToItems(), choice);
        var arrow = new FontIcon { Glyph = "\uE70D", FontFamily = Look.Icons, FontSize = 9, Foreground = Look.MutedSoft };
        button = Ui.Bare(Ui.Across(8, ("*", shown), ("auto", arrow)), name, Open, Look.Hover.Border);
        (button.Height, button.Padding, button.BorderThickness, button.BorderBrush, button.Background) = (35, new(10, 0, 10, 0), new(1), Look.MutedSoft, Look.Page);
        (button.HorizontalContentAlignment, button.HorizontalAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
        (Content, HorizontalContentAlignment, IsTabStop) = (button, HorizontalAlignment.Stretch, false);
        HorizontalAlignment = HorizontalAlignment.Left;
        Show();
    }

    /// <summary>Other things to choose from, or another choice, without telling the page.</summary>
    public void Set(T choice, IEnumerable<(T Value, string Name)>? among = null)
    {
        (Choice, choices) = (choice, among?.ToItems() ?? choices);
        Show();
    }

    private void Show()
    {
        shown.Text = choices.FirstOrDefault(item => Equals(item.Value, Choice)).Name ?? "";
        button.Named($"{name}: {shown.Text}");
    }

    private void Open()
    {
        var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedLeft };
        foreach (var (value, name) in choices)
        {
            var item = new RadioMenuFlyoutItem { Text = name, IsChecked = Equals(value, Choice), FontFamily = Look.Mono, FontSize = 12 };
            item.Click += (_, _) =>
            {
                if (Equals(value, Choice)) return;
                Set(value);
                changed(value);
            };
            menu.Items.Add(item);
        }
        menu.ShowAt(button);
    }
}

/// <summary>Which of the applications that wait for the user to show, by what they need.</summary>
internal static class AttentionFilter
{
    public static Picker<Attention?> Of(Attention? shown, Action<Attention?> changed) =>
        new("What it needs", shown, [(null, "All needs"), .. Enum.GetValues<Attention>().Select(attention => ((Attention?)attention, attention.Label))], changed);
}

/// <summary>Lists to choose from, next to each other.</summary>
internal sealed partial class Tabs<T> : StackPanel
{
    private readonly Action<T> changed;
    private readonly List<(T Value, Button Button, TextBlock Name)> tabs = [];

    public T Choice { get; private set; }

    public Tabs(string name, T choice, IEnumerable<(T Value, string Name)> choices, Action<T> changed)
    {
        (this.changed, Choice, Orientation, Spacing) = (changed, choice, Orientation.Horizontal, 4);
        foreach (var (value, tab) in choices)
        {
            var text = Ui.Line(tab);
            text.CharacterSpacing = 50;
            var button = Ui.Bare(text, tab, () => Press(value));
            (button.Height, button.Padding) = (35, new(10, 0, 10, 0));
            tabs.Add((value, button, text));
            Children.Add(button);
        }
        this.Named(name);
        Show();
    }

    /// <summary>Other names for the same tabs, such as with a new count.</summary>
    public void Rename(Func<T, string> name)
    {
        foreach (var (value, _, text) in tabs) text.Text = name(value);
        Show();
    }

    public void Set(T choice)
    {
        Choice = choice;
        Show();
    }

    private void Press(T value)
    {
        if (Equals(value, Choice)) return;
        Set(value);
        changed(value);
    }

    private void Show()
    {
        foreach (var (value, button, text) in tabs)
        {
            var isCurrent = Equals(value, Choice);
            button.Template = Look.ButtonTemplate(isCurrent ? Look.Hover.Fill : Look.Hover.Text);
            (button.Background, button.Foreground) = isCurrent ? (Look.PrimaryFill, Look.PrimaryInk) : (Look.Nothing, Look.Muted);
            button.Named(isCurrent ? $"{text.Text}, selected" : text.Text);
        }
    }
}

/// <summary>Text with a button to copy it.</summary>
internal sealed partial class Copyable : Grid
{
    public Copyable(string text, string label)
    {
        Button? copy = null;
        copy = Ui.Small("Copy", async () =>
        {
            Copy(text);
            var name = (TextBlock)copy!.Content;
            name.Text = "Copied";
            await Task.Delay(TimeSpan.FromSeconds(2));
            name.Text = "Copy";
        }).Named($"Copy {label}");
        copy.VerticalAlignment = VerticalAlignment.Top;
        Children.Add(Ui.Across(8, ("*", Ui.Text(text).Selectable()), ("auto", copy)));
        (Padding, Background, CornerRadius) = (new(10), Look.RowHover, new(6));
    }

    /// <param name="isSecret">Not kept in the clipboard's history or sent to other devices.</param>
    public static void Copy(string text, bool isSecret = false)
    {
        var data = new Windows.ApplicationModel.DataTransfer.DataPackage();
        data.SetText(text);
        Windows.ApplicationModel.DataTransfer.Clipboard.SetContentWithOptions(data, new() { IsAllowedInHistory = !isSecret, IsRoamable = !isSecret });
        // It stays there when the app quits.
        Windows.ApplicationModel.DataTransfer.Clipboard.Flush();
    }
}
