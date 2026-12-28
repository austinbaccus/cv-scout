using Microsoft.UI.Dispatching;

namespace CVScout.Desktop;

/// <summary>
/// Something a page shows from the database, which is read again each time the data changes, for as long as the page is open. It's read in
/// the background, so the window never waits for it.
/// </summary>
internal sealed class Live<T>
{
    /// <summary>The finder can save many times a second, and nobody can read that fast.</summary>
    private static readonly TimeSpan pause = TimeSpan.FromMilliseconds(100);

    private readonly AppModel app;
    private readonly Func<Func<Db, T>> prepare;
    private readonly Action<T> show;
    private readonly ProblemBox? problem;
    private readonly DispatcherQueue window = DispatcherQueue.GetForCurrentThread();
    private bool isOpen;
    private bool isReading;
    private bool hasChanged;
    private bool isOther;
    private (bool IsThere, T? Value) last;

    /// <param name="page">Reading starts when it's in the window, and stops when it's gone.</param>
    /// <param name="prepare">Called in the window each time. It returns what to read, which then runs in the background.</param>
    /// <param name="show">Called in the window when there's something new.</param>
    public Live(FrameworkElement page, AppModel app, Func<Func<Db, T>> prepare, Action<T> show, ProblemBox? problem = null)
    {
        (this.app, this.prepare, this.show, this.problem) = (app, prepare, show, problem);
        page.Loaded += (_, _) =>
        {
            if (isOpen) return;
            isOpen = true;
            app.Store.Database.Changed += Changed;
            Read();
        };
        page.Unloaded += (_, _) =>
        {
            isOpen = false;
            app.Store.Database.Changed -= Changed;
        };
    }

    /// <summary>Reads something else now, such as after a click on another list.</summary>
    public void Refresh()
    {
        isOther = true;
        Read();
    }

    private void Changed() => window.TryEnqueue(Read);

    private async void Read()
    {
        hasChanged = true;
        if (isReading) return;
        isReading = true;
        while (isOpen && hasChanged)
        {
            (hasChanged, isOther) = (false, false);
            var work = prepare();
            try
            {
                var value = await Task.Run(() => app.Store.Database.Read(work));
                // What the user no longer looks at isn't shown any more.
                if (!isOpen) break;
                if (isOther) continue;
                problem?.Show(null);
                if (!last.IsThere || !EqualityComparer<T>.Default.Equals(last.Value, value))
                {
                    last = (true, value);
                    show(value);
                }
            }
            catch (Exception error)
            {
                app.Log.Write("A page can't read its data", error);
                problem?.Show(error.Message);
            }
            if (hasChanged && !isOther) await Task.Delay(pause);
        }
        isReading = false;
    }
}

/// <summary>Says what went wrong, and takes no room while nothing did.</summary>
internal sealed partial class ProblemBox : Grid
{
    private readonly TextBlock text = Ui.Text("", Look.Danger, 12).Selectable();

    public ProblemBox()
    {
        Children.Add(text);
        (BorderBrush, BorderThickness, CornerRadius, Padding) = (Look.Danger, new(1), new(6), new(12));
        Show(null);
    }

    public void Show(string? problem)
    {
        text.Text = problem ?? "";
        Ui.Show(this, problem is not null);
    }
}

/// <summary>Something the user started, that takes a moment and can fail. The buttons it's about can't be used in the meantime.</summary>
internal sealed class Work(AppModel app)
{
    private readonly List<ContentControl> guarded = [];

    public ProblemBox Problem { get; } = new();
    public bool IsBusy { get; private set; }

    /// <summary>After it started, and after it ended.</summary>
    public event Action? Changed;

    /// <summary>Can't be used while the work goes on.</summary>
    public ContentControl Guard(UIElement content)
    {
        var guard = new ContentControl
        {
            Content = content, IsTabStop = false, IsEnabled = !IsBusy, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        guarded.Add(guard);
        guard.Unloaded += (_, _) => guarded.Remove(guard);
        return guard;
    }

    public async Task<bool> Run(Action<Store> work) => (await Run(store => { work(store); return true; })).IsDone;

    /// <summary>Does the work in the background. When it fails, <see cref="Problem"/> says why.</summary>
    public Task<(bool IsDone, T? Result)> Run<T>(Func<Store, T> work) => Run(() => Task.Run(() => work(app.Store)));

    public async Task<(bool IsDone, T? Result)> Run<T>(Func<Task<T>> work)
    {
        if (IsBusy) return (false, default);
        Set(true);
        Problem.Show(null);
        try
        {
            return (true, await work());
        }
        catch (Exception error)
        {
            app.Log.Write("Something the user started failed", error);
            Problem.Show(error.Message);
            return (false, default);
        }
        finally
        {
            Set(false);
        }
    }

    private void Set(bool isBusy)
    {
        IsBusy = isBusy;
        foreach (var guard in guarded) guard.IsEnabled = !isBusy;
        Changed?.Invoke();
    }
}
