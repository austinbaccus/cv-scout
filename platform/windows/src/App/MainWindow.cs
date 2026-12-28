using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Windows.UI.Core;

namespace CVScout.Desktop;

/// <summary>A page that does something with keys that nothing else uses.</summary>
internal interface IHearsKeys
{
    /// <summary>Whether the page used the key.</summary>
    bool Press(VirtualKey key);
}

/// <summary>The only window: the sidebar, what the user should know, and one page.</summary>
internal sealed partial class MainWindow : Window
{
    /// <summary>How tall the bar at the top is that the window buttons sit in.</summary>
    private const double Bar = 32;

    private readonly Log log;
    private readonly AppModel? app;
    private readonly TrayIcon tray;

    /// <summary>Kept, because it stops telling of changes when nothing holds it.</summary>
    private readonly Windows.UI.ViewManagement.UISettings windows = new();

    /// <summary>Everything in the window. It takes the focus when nothing else has it, so that keys always go somewhere.</summary>
    private readonly UserControl whole = new() { IsTabStop = true, UseSystemFocusVisuals = false, FontFamily = Look.Mono, FontSize = 13, Foreground = Look.Ink };
    private readonly Border sidebar = new() { Width = 209 };
    private readonly ContentControl place = new()
    {
        IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
    };
    private bool isQuitting;

    public FrameworkElement Whole => whole;

    public MainWindow(AppFolders folders, Log log)
    {
        this.log = log;
        Title = "CV Scout";
        Content = whole;
        SetUpFrame();

        UIElement content;
        try
        {
            app = new(folders, log, this);
            content = Layout(app);
        }
        catch (Exception error)
        {
            log.Write("The data can't be opened", error);
            content = Ui.Text($"CV Scout can’t open its data. {error.Message}").Selectable().AtMost(540).To(HorizontalAlignment.Center).Middle();
        }

        var toggle = Ui.Bare(new FontIcon { Glyph = "\uE700", FontFamily = Look.Icons, FontSize = 14 }, "Show or hide the sidebar", ToggleSidebar);
        (toggle.Width, toggle.Height) = (32, 26);
        toggle.Tip("Show or hide the sidebar (Ctrl+B)");
        var handle = new Border { Background = Look.Nothing };
        var bar = Ui.Across(0, ("44", app is null ? new Border() : toggle), ("*", handle));
        (bar.Height, bar.VerticalAlignment) = (Bar, VerticalAlignment.Top);
        whole.Content = new Grid { Background = Look.Page, Children = { content, bar } };
        SetTitleBar(handle);

        tray = new(Win32Interop.GetWindowFromWindowId(AppWindow.Id), Path.Combine(AppContext.BaseDirectory, "icon.ico"), Open,
            ("Open CV Scout", Open), ("Check for updates", () => { Open(); _ = app?.Updates.LookNow(); }), ("Quit", Quit));
        AppWindow.Closing += (_, closing) =>
        {
            // The finder and agents can go on working without a window.
            closing.Cancel = !isQuitting && app is not null;
            if (closing.Cancel) Close(app!);
            else if (!isQuitting) Quit();
        };
    }

    private void SetUpFrame()
    {
        ExtendsContentIntoTitleBar = true;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "icon.ico"));
        whole.ActualThemeChanged += (_, _) => Paint();
        windows.ColorValuesChanged += (_, _) => DispatcherQueue.TryEnqueue(Paint);
        Paint();
        whole.Loaded += (_, _) =>
        {
            var scale = whole.XamlRoot.RasterizationScale;
            if (AppWindow.Presenter is OverlappedPresenter frame)
                (frame.PreferredMinimumWidth, frame.PreferredMinimumHeight) = ((int)(960 * scale), (int)(500 * scale));
            // As large as it fits on the screen.
            var screen = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
            var (width, height) = (Math.Min((int)(1440 * scale), screen.Width), Math.Min((int)(900 * scale), screen.Height));
            AppWindow.MoveAndResize(new(screen.X + (screen.Width - width) / 2, screen.Y + (screen.Height - height) / 2, width, height));
            whole.Focus(FocusState.Programmatic);
        };
    }

    private void Paint()
    {
        Look.Use(whole.ActualTheme);
        var buttons = AppWindow.TitleBar;
        (buttons.ButtonBackgroundColor, buttons.ButtonInactiveBackgroundColor) = (Colors.Transparent, Colors.Transparent);
        (buttons.ButtonForegroundColor, buttons.ButtonInactiveForegroundColor) = (Look.Ink.Color, Look.MutedSoft.Color);
        (buttons.ButtonHoverBackgroundColor, buttons.ButtonHoverForegroundColor) = (Look.RowHover.Color, Look.Ink.Color);
    }

    // What's in it

    private UIElement Layout(AppModel app)
    {
        sidebar.Child = Ui.Across(0, ("*", new Sidebar(app)), ("auto", Ui.UprightRule()));
        sidebar.Show(app.Settings.IsSidebarShown);
        var page = Ui.Down(("auto", new UpdateBanner(app)), ("auto", new SetUpBanner(app)), ("*", place));
        page.Margin = new(0, Bar, 0, 0);

        void ShowPage()
        {
            place.Content = app.Page switch
            {
                PageName.Stats => new StatsPage(app),
                PageName.Jobs => new JobsPage(app),
                PageName.Applications => new ApplicationsPage(app),
                PageName.Sources => new SourcesPage(app),
                PageName.AboutMe => new AboutMePage(app),
                PageName.Mcp => new McpPage(app),
                PageName.Accounts => new AccountsPage(app),
                _ => new SettingsPage(app),
            };
            StopTyping();
        }
        app.PageChanged += ShowPage;
        ShowPage();
        AddKeys(app);
        return Ui.Across(0, ("auto", sidebar), ("*", page));
    }

    private void ToggleSidebar()
    {
        app?.Change(settings => settings with { IsSidebarShown = !settings.IsSidebarShown });
        sidebar.Show(app?.Settings.IsSidebarShown == true);
    }

    // Keys

    private void AddKeys(AppModel app)
    {
        foreach (var page in Enum.GetValues<PageName>()) whole.OnKey(VirtualKey.Number1 + (int)page, VirtualKeyModifiers.Control, () => app.Open(page));
        const VirtualKey Comma = (VirtualKey)188;
        whole.OnKey(Comma, VirtualKeyModifiers.Control, () => app.Open(PageName.Settings)).OnKey(VirtualKey.B, VirtualKeyModifiers.Control, ToggleSidebar);
        whole.PreviewKeyDown += (_, press) =>
        {
            if (place.Content is IHearsKeys page && !IsTyping && !IsShortcut) press.Handled = page.Press(press.Key);
        };
        // A click next to everything ends typing.
        whole.PointerPressed += (_, _) => StopTyping();
    }

    /// <summary>Whether keys belong to a field or an open menu.</summary>
    private bool IsTyping => FocusManager.GetFocusedElement(whole.XamlRoot) is TextBox or MenuFlyoutItemBase or MenuFlyoutPresenter;

    private static bool IsShortcut => new[] { VirtualKey.Control, VirtualKey.Menu, VirtualKey.LeftWindows, VirtualKey.RightWindows }
        .Any(key => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down));

    /// <summary>Takes the cursor out of the field the user typed in, so that keys go to the page again.</summary>
    public void StopTyping() => whole.Focus(FocusState.Programmatic);

    // Opening and closing

    public void Open()
    {
        AppWindow.Show();
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } frame) frame.Restore();
        Activate();
        Native.SetForegroundWindow(Win32Interop.GetWindowFromWindowId(AppWindow.Id));
    }

    private void Close(AppModel app)
    {
        AppWindow.Hide();
        if (app.Settings.KnowsItStaysOpen) return;
        tray.Say("CV Scout is still running", "So the finder and your agents can go on working. Right click its icon here to quit.");
        app.Change(settings => settings with { KnowsItStaysOpen = true });
    }

    public async void Quit()
    {
        if (isQuitting) return;
        isQuitting = true;
        AppWindow.Hide();
        tray.Dispose();
        try
        {
            if (app is not null) await app.Close();
        }
        catch (Exception error)
        {
            log.Write("The app didn't stop as it should", error);
        }
        WindowsApp.Current.Exit();
    }
}

internal sealed partial class Sidebar : Grid
{
    public Sidebar(AppModel app)
    {
        var name = Ui.Row(12, Marks.Logo(28), Ui.Heading("CV SCOUT").Middle()).Inset(8, 14, 8, 20);
        var items = Ui.Column(4);
        void Show()
        {
            items.Children.Clear();
            foreach (var page in Enum.GetValues<PageName>()) items.Children.Add(Item(app, page));
        }
        app.PageChanged += Show;
        Show();
        Padding = new(12, 32, 12, 16);
        Children.Add(Ui.Column(0, name, items).Named("Pages"));
    }

    private static Button Item(AppModel app, PageName page)
    {
        var isCurrent = app.Page == page;
        var name = page switch { PageName.AboutMe => "About Me", PageName.Mcp => "MCP", _ => page.ToString() };
        var item = Ui.Bare(Ui.Label(name), isCurrent ? $"{name}, open" : name, () => app.Open(page), isCurrent ? Look.Hover.Fill : Look.Hover.Text);
        (item.Height, item.Padding) = (33, new(11, 0, 11, 0));
        (item.HorizontalAlignment, item.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left);
        if (isCurrent) (item.Background, item.Foreground) = (Look.PrimaryFill, Look.PrimaryInk);
        return item.Tip($"Ctrl+{(int)page + 1}");
    }
}

/// <summary>There when a newer version is.</summary>
internal sealed partial class UpdateBanner : Grid
{
    public UpdateBanner(AppModel app)
    {
        void Show()
        {
            var updates = app.Updates;
            Ui.Show(this, updates.Release is not null);
            if (updates.Release is not { } release) return;
            var text = updates.IsInstalling
                ? $"Downloading version {release.Version}. The app restarts by itself."
                : string.Join(' ', new[] { $"Version {release.Version} is available.", updates.Problem }.OfType<string>());
            this.Only(Ui.Box(Ui.Across(8, ("*", Ui.Note(text).Middle()),
                ("auto", updates.Problem is null ? null : Ui.Outside("Download it yourself", release.Page.AbsoluteUri)),
                ("auto", Ui.Button(updates.IsInstalling ? "Updating…" : "Update", () => _ = updates.Install(), Ui.Kind.Primary).Enabled(!updates.IsInstalling))), Look.Brand));
        }
        Margin = new(24, 12, 24, 0);
        app.Updates.Changed += Show;
        Show();
    }
}

/// <summary>There until the user's documents are written, because nothing is searched before that.</summary>
internal sealed partial class SetUpBanner : Grid
{
    public SetUpBanner(AppModel app)
    {
        var isMissing = false;
        void Show()
        {
            Ui.Show(this, isMissing && app.Page is not (PageName.AboutMe or PageName.Mcp));
            this.Only(Ui.Box(Ui.Across(8,
                ("*", Ui.Note("Welcome! Before jobs can be found for you, your agent has to know about you. Connect it on the MCP page, then paste the set-up prompt. To bring over what you have from another CV Scout, import it in the settings.")),
                ("auto", Ui.Button("Open MCP", () => app.Open(PageName.Mcp))),
                ("auto", app.Page == PageName.Settings ? null : Ui.Button("Open settings", () => app.Open(PageName.Settings)))), Look.Hairline));
        }
        Margin = new(24, 12, 24, 0);
        app.PageChanged += Show;
        // The window hears of the changes, because what isn't shown is never loaded.
        _ = new Live<Items<PersonalDocument>>(app.Window.Whole, app, () => app.Store.MissingDocuments, missing =>
        {
            isMissing = missing.Count > 0;
            Show();
        });
        Show();
    }
}
