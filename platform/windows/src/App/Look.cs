using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Markup;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace CVScout.Desktop;

/// <summary>
/// The colors and fonts of the YTD / Abacus Binary look. Taken from platform/web/website/src/styles/theme.css.
///
/// There is one brush for each color. When Windows changes between light and dark, the brushes change, and everything painted with them.
/// </summary>
internal static class Look
{
    private sealed record Tint(SolidColorBrush Brush, uint Light, uint Dark, UIElementType Contrast);

    private static readonly List<Tint> tints = [];

    public static readonly SolidColorBrush Page = New(0xFFFFFF, 0x101010, UIElementType.Window);
    public static readonly SolidColorBrush Ink = New(0x101010, 0xFFFFFF, UIElementType.WindowText);
    public static readonly SolidColorBrush Muted = New(0x555555, 0xCCCCCC, UIElementType.WindowText);
    public static readonly SolidColorBrush MutedSoft = New(0x6E6E6E, 0x888888, UIElementType.WindowText);
    public static readonly SolidColorBrush Hairline = New(0xE0E0E0, 0x555555, UIElementType.WindowText);
    public static readonly SolidColorBrush BorderStrong = New(0x101010, 0xCCCCCC, UIElementType.Highlight);
    public static readonly SolidColorBrush BorderSoft = New(0xC8C8C8, 0x888888, UIElementType.WindowText);
    public static readonly SolidColorBrush PrimaryFill = New(0x101010, 0xCCCCCC, UIElementType.Highlight);
    public static readonly SolidColorBrush PrimaryFillHover = New(0x6E6E6E, 0xEFEFEF, UIElementType.Highlight);
    public static readonly SolidColorBrush PrimaryInk = New(0xFFFFFF, 0x101010, UIElementType.HighlightText);
    public static readonly SolidColorBrush RowHover = New(0xF5F5F5, 0x1C1C1C, UIElementType.Window);
    public static readonly SolidColorBrush CellEmpty = New(0xE0E0E0, 0x333333, UIElementType.GrayText);
    public static readonly SolidColorBrush CellOver = New(0x6E6E6E, 0x999999, UIElementType.WindowText);
    public static readonly SolidColorBrush Danger = New(0xC02626, 0xFF6B6B, UIElementType.WindowText);

    /// <summary>The one hue the app owns. It doesn't change between light and dark.</summary>
    public static readonly SolidColorBrush Brand = New(0xFF951F, 0xFF951F, UIElementType.Highlight);
    public static readonly SolidColorBrush BrandInk = New(0xA35400, 0xFF951F, UIElementType.WindowText);

    /// <summary>What's on the orange. It's the same in light and dark too.</summary>
    public static readonly SolidColorBrush OnBrand = New(0x101010, 0x101010, UIElementType.HighlightText);

    /// <summary>How busy a day was, from nothing to the most.</summary>
    public static readonly Items<Brush> Activity =
    [
        New(0xE6E6E6, 0x2A2A2A, UIElementType.GrayText),
        .. new[] { 0.35, 0.57, 0.8, 1 }.Select(share => new SolidColorBrush(Of(0xFF951F)) { Opacity = share }),
    ];

    /// <summary>What can be clicked although nothing is painted there.</summary>
    public static readonly SolidColorBrush Nothing = new(Microsoft.UI.Colors.Transparent);

    /// <summary>Windows 11 has the first one, and every Windows the second.</summary>
    public static readonly FontFamily Mono = new("Cascadia Mono, Consolas");

    /// <summary>The dot-matrix face of the headings. Doto comes with the app, with its license next to it.</summary>
    public static readonly FontFamily Dots = new("ms-appx:///shared/fonts/Doto-Black.ttf#Doto Black");
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    private static readonly UISettings windows = new();
    private static readonly AccessibilitySettings accessibility = new();

    private static SolidColorBrush New(uint light, uint dark, UIElementType contrast)
    {
        var brush = new SolidColorBrush(Of(light));
        tints.Add(new(brush, light, dark, contrast));
        return brush;
    }

    private static Color Of(uint hex) => Color.FromArgb(0xFF, (byte)(hex >> 16), (byte)(hex >> 8), (byte)hex);

    public static void Use(ElementTheme theme)
    {
        // Someone who turned on a contrast theme gets its colors, and not the app's.
        var isContrast = accessibility.HighContrast;
        foreach (var tint in tints)
            tint.Brush.Color = isContrast ? windows.UIElementColor(tint.Contrast) : Of(theme == ElementTheme.Dark ? tint.Dark : tint.Light);
    }

    /// <summary>Paints the controls that come with Windows in the app's colors, and adds the app's own buttons.</summary>
    public static void AddTo(ResourceDictionary resources)
    {
        void Paint(Brush brush, params string[] names)
        {
            foreach (var name in names) resources[name] = brush;
        }
        static string[] States(string name) => [name, $"{name}PointerOver", $"{name}Pressed", $"{name}Disabled"];

        resources["ContentControlThemeFontFamily"] = Mono;
        resources["ControlContentThemeFontSize"] = 13.0;
        resources["ControlCornerRadius"] = new CornerRadius(6);
        resources["OverlayCornerRadius"] = new CornerRadius(8);

        Paint(Page, "TextControlBackground", "TextControlBackgroundPointerOver", "TextControlBackgroundFocused", "TextControlBackgroundDisabled");
        Paint(Ink, "TextControlForeground", "TextControlForegroundPointerOver", "TextControlForegroundFocused");
        Paint(MutedSoft, "TextControlBorderBrush", "TextControlBorderBrushDisabled", "TextControlPlaceholderForeground",
            "TextControlPlaceholderForegroundPointerOver", "TextControlPlaceholderForegroundFocused", "TextControlForegroundDisabled");
        Paint(BorderStrong, "TextControlBorderBrushPointerOver");
        Paint(Brand, "TextControlBorderBrushFocused");
        resources["TextControlBorderThemeThicknessFocused"] = new Thickness(1);
        resources["TextControlThemePadding"] = new Thickness(10, 8, 10, 6);

        foreach (var state in new[] { "Checked", "Unchecked" }) Paint(Ink, States($"CheckBoxForeground{state}"));
        Paint(PrimaryFill, [.. States("CheckBoxCheckBackgroundFillChecked"), .. States("CheckBoxCheckBackgroundStrokeChecked")]);
        Paint(PrimaryInk, States("CheckBoxCheckGlyphForegroundChecked"));
        Paint(Page, States("CheckBoxCheckBackgroundFillUnchecked"));
        Paint(MutedSoft, States("CheckBoxCheckBackgroundStrokeUnchecked"));

        Paint(RowHover, "ListViewItemBackgroundPointerOver", "ListViewItemBackgroundPressed", "ListViewItemBackgroundSelected",
            "ListViewItemBackgroundSelectedPointerOver", "ListViewItemBackgroundSelectedPressed");
        Paint(Brand, "ListViewItemSelectionIndicatorBrush", "ListViewItemSelectionIndicatorPointerOverBrush", "ListViewItemSelectionIndicatorPressedBrush");

        Paint(Page, "ToolTipBackground", "ToolTipBackgroundBrush", "MenuFlyoutPresenterBackground", "ContentDialogBackground", "ContentDialogTopOverlay",
            "CalendarDatePickerBackground", "CalendarDatePickerBackgroundPointerOver", "CalendarDatePickerBackgroundPressed", "CalendarDatePickerBackgroundFocused");
        Paint(Ink, "ToolTipForeground", "ToolTipForegroundBrush", "MenuFlyoutItemForeground", "MenuFlyoutItemForegroundPointerOver", "ContentDialogForeground");
        Paint(Hairline, "ToolTipBorderBrush", "MenuFlyoutPresenterBorderBrush", "MenuFlyoutSeparatorBackground", "ContentDialogBorderBrush");
        Paint(RowHover, "MenuFlyoutItemBackgroundPointerOver", "MenuFlyoutItemBackgroundPressed");
        Paint(MutedSoft, "CalendarDatePickerBorderBrush");
        Paint(BorderStrong, "CalendarDatePickerBorderBrushPointerOver", "CalendarDatePickerBorderBrushPressed");
        resources["ContentDialogMaxWidth"] = 760.0;
        resources["ContentDialogMaxHeight"] = 860.0;
        resources["ContentDialogPadding"] = new Thickness(0);
        resources["ToolTipMaxWidth"] = 480.0;

        (string, Brush)[] own =
        [
            ("ScoutInk", Ink), ("ScoutMuted", Muted), ("ScoutBorderStrong", BorderStrong), ("ScoutPrimaryFillHover", PrimaryFillHover),
            ("ScoutRowHover", RowHover), ("ScoutBrand", Brand),
        ];
        foreach (var (name, brush) in own) resources[name] = brush;
    }

    /// <summary>What happens to a button under the pointer. Its colors are set on the button itself.</summary>
    public enum Hover { Border, Fill, Text, Circle }

    private static readonly Dictionary<Hover, ControlTemplate> templates = [];

    public static ControlTemplate ButtonTemplate(Hover hover)
    {
        if (templates.TryGetValue(hover, out var known)) return known;
        var over = hover switch
        {
            Hover.Border => """<Setter Target="Face.BorderBrush" Value="{ThemeResource ScoutBorderStrong}" />""",
            Hover.Circle => """<Setter Target="Face.BorderBrush" Value="{ThemeResource ScoutBrand}" /><Setter Target="Face.Background" Value="{ThemeResource ScoutRowHover}" />""",
            Hover.Fill => """<Setter Target="Face.Background" Value="{ThemeResource ScoutPrimaryFillHover}" />""",
            _ => """<Setter Target="Words.Foreground" Value="{ThemeResource ScoutInk}" /><Setter Target="Face.Background" Value="{ThemeResource ScoutRowHover}" />""",
        };
        return templates[hover] = (ControlTemplate)XamlReader.Load(
            $$"""
            <ControlTemplate TargetType="Button" xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
              <Border x:Name="Face" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                      BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="{TemplateBinding CornerRadius}" Padding="{TemplateBinding Padding}">
                <VisualStateManager.VisualStateGroups>
                  <VisualStateGroup x:Name="CommonStates">
                    <VisualState x:Name="Normal" />
                    <VisualState x:Name="PointerOver"><VisualState.Setters>{{over}}</VisualState.Setters></VisualState>
                    <VisualState x:Name="Pressed"><VisualState.Setters><Setter Target="Face.Opacity" Value="0.7" /></VisualState.Setters></VisualState>
                    <VisualState x:Name="Disabled"><VisualState.Setters><Setter Target="Face.Opacity" Value="0.45" /></VisualState.Setters></VisualState>
                  </VisualStateGroup>
                </VisualStateManager.VisualStateGroups>
                <ContentPresenter x:Name="Words" Foreground="{TemplateBinding Foreground}" Content="{TemplateBinding Content}"
                                  HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}" />
              </Border>
            </ControlTemplate>
            """);
    }
}
