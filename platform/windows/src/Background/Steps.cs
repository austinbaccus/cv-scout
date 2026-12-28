namespace CVScout.Background;

/// <summary>How the MCP server is doing.</summary>
/// <param name="Port">Where it listens, once it does.</param>
/// <param name="Problem">Why it doesn't. It keeps trying, because the other program may stop.</param>
public sealed record ServerState(int? Port = null, string? Problem = null)
{
    public string Text => Problem ?? (Port is { } port ? $"The MCP server listens on port {port}" : "The MCP server is starting");
}

/// <summary>What goes on for as long as the app runs, also without a window: the MCP server, the finder and the resume maker.</summary>
public sealed class Steps(Store store, AppFolders folders, string version, Log log) : IAsyncDisposable
{
    private static readonly TimeSpan retry = TimeSpan.FromSeconds(10);

    private readonly CancellationTokenSource quitting = new();
    private Task making = Task.CompletedTask;
    private Running serving = Running.Nothing;
    private Running finding = Running.Nothing;

    /// <summary>A step that can be stopped, to start it again with other settings.</summary>
    private sealed record Running(Task Work, CancellationTokenSource Stop)
    {
        public static Running Nothing => new(Task.CompletedTask, new());

        public Running Replace(Func<CancellationToken, Task> work, CancellationToken quitting)
        {
            Stop.Cancel();
            var stop = CancellationTokenSource.CreateLinkedTokenSource(quitting);
            // The old one first has to let go of its port.
            return new(Task.Run(async () =>
            {
                await Work.ConfigureAwait(false);
                await work(stop.Token).ConfigureAwait(false);
            }), stop);
        }
    }

    public ServerState Server { get; private set { if (field != value) { field = value; ServerChanged?.Invoke(); } } } = new();

    /// <summary>On any thread.</summary>
    public event Action? ServerChanged;

    /// <param name="finds">Whether to read job sites. A build server shouldn't bother them.</param>
    public void Start(AppSettings settings, bool finds = true)
    {
        making = Task.Run(async () =>
        {
            try
            {
                await new ResumeMaker.ResumeMaker(store, folders.Fonts, text => log.Write(text)).Run(quitting.Token).ConfigureAwait(false);
            }
            catch (Exception error)
            {
                log.Write("The resume maker can't start", error);
            }
        });
        Use(settings, finds);
    }

    /// <summary>Starts the MCP server and the finder with these settings, and stops the ones that ran with the old settings.</summary>
    public void Use(AppSettings settings, bool finds = true)
    {
        serving = serving.Replace(stop => Serve(settings.Server, stop), quitting.Token);
        if (!finds) return;
        var finder = new JobFinder.Finder(store, folders.Companies, TimeSpan.FromHours(settings.FinderHours), text => log.Write(text));
        finding = finding.Replace(finder.Run, quitting.Token);
    }

    private async Task Serve(ServerSettings settings, CancellationToken stop)
    {
        Server = new();
        var claude = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude");
        while (!stop.IsCancellationRequested)
        {
            try
            {
                await using var server = await AgentServer.AgentServer.Start(
                    store, folders.Catalog, version, settings, text => log.Write(text), claude).ConfigureAwait(false);
                Server = new(server.Port);
                log.Write($"The MCP server listens on port {server.Port}");
                await Wait(Timeout.InfiniteTimeSpan, stop).ConfigureAwait(false);
            }
            catch (Exception error)
            {
                if (Server.Problem is null) log.Write($"The MCP server can't use port {settings.Port} yet", error);
                Server = new(Problem: $"Agents can’t connect, because another program uses port {settings.Port}. Stop that one, or choose another port in the settings.");
                await Wait(retry, stop).ConfigureAwait(false);
            }
        }
    }

    private static async Task Wait(TimeSpan time, CancellationToken stop)
    {
        try { await Task.Delay(time, stop).ConfigureAwait(false); } catch (OperationCanceledException) { }
    }

    public async ValueTask DisposeAsync()
    {
        await quitting.CancelAsync().ConfigureAwait(false);
        // What still waits for a slow site can be cut off.
        await Task.WhenAny(Task.WhenAll(serving.Work, finding.Work, making), Task.Delay(TimeSpan.FromSeconds(5))).ConfigureAwait(false);
    }
}
