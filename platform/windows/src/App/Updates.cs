using CVScout.Updater;

namespace CVScout.Desktop;

/// <summary>Looks for a newer version now and then, and installs it when the user asks for it.</summary>
internal sealed class Updates
{
    private static readonly TimeSpan pause = TimeSpan.FromHours(6);

    private readonly AppModel app;
    private readonly Updater.Updater? updater;

    public Release? Release { get; private set; }
    public bool IsInstalling { get; private set; }
    public string? Problem { get; private set; }
    public event Action? Changed;

    public Updates(AppModel app)
    {
        this.app = app;
        var given = Environment.GetEnvironmentVariable("CV_SCOUT_RELEASES");
        // Only what was installed can be replaced by an installer. A build in someone's own folder can't.
        if (given == "off" || !File.Exists(Path.Combine(AppContext.BaseDirectory, "unins000.exe"))) return;
        updater = new(AppModel.Version, app.Folders.Update, given is null ? null : new(given));
        KeepLooking();
    }

    private async void KeepLooking()
    {
        while (true)
        {
            try { await Look(); } catch (UpdateProblem problem) { app.Log.Write("Looking for an update failed", problem); }
            await Task.Delay(pause);
        }
    }

    private async Task Look()
    {
        if (updater is null || IsInstalling) return;
        Release = await updater.Find();
        if (Release is not null && updater.HasFailed(Release)) Problem = "The last try didn’t replace the app.";
        Changed?.Invoke();
    }

    /// <summary>When the user asks, which always says what came of it.</summary>
    public async Task LookNow()
    {
        if (updater is null)
        {
            await Message.Show(app, "No updates here", "This copy wasn’t installed, so it can’t update itself.");
            return;
        }
        try
        {
            await Look();
        }
        catch (UpdateProblem problem)
        {
            await Message.Show(app, "Couldn’t look for an update", problem.Message);
            return;
        }
        if (Release is not { } release) await Message.Show(app, "You have the newest version", $"CV Scout {AppModel.Version}");
        else if (await Message.Show(app, $"Version {release.Version} is available",
            $"You have {AppModel.Version}. The app restarts to update itself, and keeps your data.", "Update")) await Install();
    }

    public async Task Install()
    {
        if (updater is null || Release is not { } release || IsInstalling) return;
        (IsInstalling, Problem) = (true, null);
        Changed?.Invoke();
        try
        {
            await updater.Install(release);
            app.Log.Write($"Version {release.Version} takes over");
            app.Window.Quit();
        }
        catch (Exception error)
        {
            app.Log.Write("The update failed", error);
            (IsInstalling, Problem) = (false, error.Message);
            Changed?.Invoke();
        }
    }
}
