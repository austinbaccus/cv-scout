using System.Reflection;
using Microsoft.UI.Dispatching;

namespace CVScout.Desktop;

/// <summary>The pages, in the order of the sidebar.</summary>
internal enum PageName { Jobs, Stats, Applications, Sources, AboutMe, Mcp, Accounts, Settings }

/// <summary>What the whole window shares.</summary>
internal sealed class AppModel
{
    /// <summary>The build server shouldn't bother job sites.</summary>
    private static readonly bool finds = Environment.GetEnvironmentVariable("CV_SCOUT_FINDER") != "off";

    private readonly DispatcherQueue window = DispatcherQueue.GetForCurrentThread();

    public static string Version { get; } = Assembly.GetExecutingAssembly().GetName().Version!.ToString(3);

    public AppFolders Folders { get; }
    public Log Log { get; }
    public AppSettings Settings { get; private set; }
    public Store Store { get; }
    public Steps Steps { get; }
    public Updates Updates { get; }
    public MainWindow Window { get; }
    public ElementTheme Theme => ((FrameworkElement)Window.Content).ActualTheme;
    public bool HasDialog { get; set; }

    public PageName Page { get; private set { field = value; PageChanged?.Invoke(); } }
    public event Action? PageChanged;

    public AppModel(AppFolders folders, Log log, MainWindow window)
    {
        (Folders, Log, Window) = (folders, log, window);
        Settings = AppSettings.Read(folders.Settings);
        // The build server can't share its ports.
        if (int.TryParse(Environment.GetEnvironmentVariable("CV_SCOUT_PORT"), out var port)) Settings = Settings with { Port = port };
        Store = new(folders.Store);
        log.Write("The data is open");
        Steps = new(Store, folders, Version, log);
        Steps.Start(Settings, finds);
        Updates = new(this);
    }

    public void Open(PageName page) => Page = page;

    public void Change(Func<AppSettings, AppSettings> change)
    {
        var old = Settings;
        Settings = change(old);
        try
        {
            Settings.Save(Folders.Settings);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            Log.Write("The settings can't be saved", error);
        }
        if (old.Server != Settings.Server || old.FinderHours != Settings.FinderHours) Steps.Use(Settings, finds);
    }

    /// <summary>Runs something in the window, from any thread.</summary>
    public void InWindow(Action action) => window.TryEnqueue(() => action());

    public async Task Close()
    {
        await Steps.DisposeAsync();
        Store.Dispose();
        Log.Write("CV Scout quits");
    }
}
