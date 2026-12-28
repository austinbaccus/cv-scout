using Windows.System;

namespace CVScout.Desktop;

/// <summary>The list of jobs, as long as the window is high, with the picked one next to it.</summary>
internal sealed partial class JobsPage : Grid, IHearsKeys
{
    private const double RowHeight = 32;

    private readonly AppModel app;
    private readonly Work work;
    private readonly JobBrowser browser = new();
    private readonly Live<JobPage> live;
    private readonly Table<Job> table;
    private readonly TextBlock empty = Ui.Note("").Inset(20);
    private readonly TextBlock pageNumber = Ui.Label("");
    private readonly Button previous, next;
    private readonly ColumnDefinition listColumn = new();
    private readonly ContentControl opened = new()
    {
        IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
    };
    private long? openedJob;

    public JobsPage(AppModel app)
    {
        (this.app, work) = (app, new(app));
        table = new("Jobs", job => job.Id, job => $"{job.Title} at {job.Company}", RowHeight, scrolls: false)
        {
            Sorted = column => Change(() => browser.SortBy((JobSort)column)), Picked = job => { browser.Pick(job.Id); ShowOpened(); }, Margin = new(8, 0, 8, 0),
        };
        (previous, next) = (Ui.Small("Previous  Q", () => Change(() => browser.TurnPage(-1))), Ui.Small("Next  E", () => Change(() => browser.TurnPage(1))));
        var problem = new ProblemBox();
        live = new(this, app, () => { var query = browser.Query; return db => app.Store.Jobs(db, query); }, page => { browser.Show(page); ShowList(); }, problem);

        var area = new Grid { Children = { table, empty } };
        area.SizeChanged += (_, size) =>
        {
            table.Use(Columns(size.NewSize.Width));
            // The titles take one row.
            Change(() => browser.Fit((int)(size.NewSize.Height / RowHeight) - 1));
        };
        var pager = Ui.Across(0, ("*", previous.To(HorizontalAlignment.Left)), ("auto", pageNumber), ("*", next.To(HorizontalAlignment.Right)));
        pager.Padding = new(20, 12, 20, 12);
        var list = Ui.Down(
            ("auto", Ui.Column(12, Toolbar(), work.Problem, problem).Inset(20)), ("auto", Ui.Rule()), ("*", area), ("auto", Ui.Rule()), ("auto", pager));

        ColumnDefinitions.Add(listColumn);
        ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        ColumnDefinitions.Add(new());
        foreach (var (column, part) in new FrameworkElement[] { list, Ui.UprightRule(), opened }.Index())
        {
            SetColumn(part, column);
            Children.Add(part);
        }
        SizeChanged += (_, size) =>
        {
            listColumn.Width = new(Math.Max(520, size.NewSize.Width * 0.62));
            if (opened.Content is JobView view) view.IsNarrow = IsNarrow;
        };
    }

    private bool IsNarrow => ActualWidth - listColumn.Width.Value < 480;

    private StackPanel Toolbar()
    {
        void Done() => app.Window.StopTyping();
        var tabs = new Tabs<JobList>("Which jobs", browser.List,
            [(JobList.New, "To review"), (JobList.Held, "Held"), (JobList.Accepted, "Interested"), (JobList.Rejected, "Not interested")], Open);
        var remote = new Picker<bool?>("Remote", null, [(null, "Remote or not"), (true, "Remote: yes"), (false, "Remote: no")], isRemote => Change(() => browser.Remote = isRemote));
        var add = Ui.Button("Add a job", async () =>
        {
            var form = new AddJob(app);
            await form.Open();
            if (!form.IsAdded) return;
            tabs.Set(JobList.Accepted);
            Open(JobList.Accepted);
        });
        return Ui.Column(8, tabs, Ui.Across(8, ("*", new SearchBox("", text => Change(() => browser.Search = text), Done)), ("auto", remote), ("auto", add)));

        void Open(JobList list)
        {
            Change(() => browser.Open(list));
            table.Use(Columns(table.ActualWidth + 16));
            Done();
        }
    }

    /// <summary>Moves through the lists. What isn't here yet is read.</summary>
    private void Change(Action move)
    {
        var before = browser.Query;
        move();
        if (browser.Query != before) live.Refresh();
        ShowList();
    }

    /// <summary>Q and E turn the page. W, A, S, D and the arrow keys move between jobs.</summary>
    public bool Press(VirtualKey key)
    {
        Action? move = key switch
        {
            VirtualKey.Q => () => browser.TurnPage(-1),
            VirtualKey.E => () => browser.TurnPage(1),
            VirtualKey.W or VirtualKey.A or VirtualKey.Up or VirtualKey.Left => () => browser.Step(-1),
            VirtualKey.S or VirtualKey.D or VirtualKey.Down or VirtualKey.Right => () => browser.Step(1),
            _ => null,
        };
        if (move is not null) Change(move);
        return move is not null;
    }

    // The list

    /// <summary>Without room for everything, where and when matter least.</summary>
    private IEnumerable<Column<Job>> Columns(double width)
    {
        var isInterested = browser.List == JobList.Accepted;
        static Column<Job> Column(JobSort sort, string name, string width, Func<Job, FrameworkElement> cell, bool isNumber = false) =>
            new(name, width, cell) { Sort = sort, IsNumber = isNumber };
        static TextBlock Text(string? text) => Ui.Line(text ?? "", Look.Muted);

        yield return Column(JobSort.Title, "Title", "*", job => Ui.Line(job.Title, Look.Ink));
        yield return Column(JobSort.Company, "Company", width > 620 ? "120" : "108", job => Text(job.Company));
        if (width > 760) yield return Column(JobSort.Location, "Location", $"{(int)(width * 0.16)}", job => Text(job.Location));
        if (width > (isInterested ? 1060 : 900)) yield return Column(JobSort.Workplace, "Mode", "76", job => Text(job.WorkMode));
        if (width > (isInterested ? 760 : 620)) yield return Column(JobSort.Pay, "Pay", "104", job => Text(job.Pay), isNumber: true);
        if (width > (isInterested ? 960 : 820)) yield return Column(JobSort.Posted, "Posted", "96", job => Text(job.PostedAt?.Ago(app.Store.Now)), isNumber: true);
        // The job next to the list shows the fit too.
        if (width > 620 || !isInterested) yield return Column(JobSort.Fit, "Fit", "84", job => Marks.Fit(job.Fit, job.FitReason));
        if (isInterested) yield return Column(JobSort.Progress, "Progress", "108", job => job.Progress is { } progress ? Marks.Progress(progress) : new Border());
        yield return new("", "84", Buttons) { IsNumber = true };
    }

    private void ShowList()
    {
        if (browser.Jobs is not { } jobs) return;
        table.ShowSort(browser.Sort == JobSort.Best ? null : browser.Sort, browser.IsDescending);
        table.Pick(browser.Current?.Id);
        table.Show(jobs);
        table.Show(jobs.Count > 0);
        empty.Show(jobs.Count == 0);
        empty.Text = Empty;
        pageNumber.Text = $"PAGE {(browser.PageNumber + 1).Grouped()} OF {browser.PageCount.Grouped()}";
        pageNumber.Named($"Page {browser.PageNumber + 1} of {browser.PageCount}");
        previous.IsEnabled = browser.PageNumber > 0;
        next.IsEnabled = browser.PageNumber + 1 < browser.PageCount;
        ShowOpened();
    }

    private void ShowOpened()
    {
        var job = browser.Current?.Id;
        if (job == openedJob) return;
        openedJob = job;
        table.Pick(job);
        opened.Content = job is { } id ? new JobView(app, id, () => browser.Leave(id)) { IsNarrow = IsNarrow } : null;
    }

    private string Empty => (browser.Search != "" || browser.Remote is not null, browser.List) switch
    {
        (true, _) => "No job matches that search and filter.",
        (_, JobList.New) => "Every job found so far has been reviewed.",
        (_, JobList.Held) => "Nothing is held back. “To review” shows two jobs per company, and any others wait here until it’s their turn.",
        (_, JobList.Accepted) => "Nothing here yet. Jobs you or an agent pick under “To review” wait here until you apply.",
        _ => "No jobs here.",
    };

    // Deciding

    private StackPanel Buttons(Job job)
    {
        var buttons = Ui.Row(2);
        if (job.ApplicationId is null)
        {
            if (job.Status != JobStatus.Accepted)
            {
                buttons.Children.Add(Ui.Icon("\uE8E1", "I’m interested", $"Interested in {job.Title}", () => Decide(job, true)));
            }
            else
            {
                var isApproved = job.Progress == JobProgress.Approved;
                var help = isApproved ? "Approved. Click to undo" : job.ClosedAt is not null ? "This posting was taken down"
                    : job.Progress == JobProgress.ToApprove ? "Approve the application, so an agent sends it" : "Can be approved once the application is prepared";
                buttons.Children.Add(Ui.Icon(isApproved ? "\uE73A" : "\uE73E", help, $"Approve the application for {job.Title}", () => Approve(job))
                    .Enabled(isApproved || (job.Progress == JobProgress.ToApprove && job.ClosedAt is null)));
            }
            if (job.Status != JobStatus.Rejected)
                buttons.Children.Add(Ui.Icon("\uE8E0", "Not interested", $"Not interested in {job.Title}", () => Decide(job, false)));
        }
        buttons.Children.Add(Ui.Icon("\uE8A7", "Open the posting", $"Open the posting for {job.Title}", () => Ui.OpenPage(job.Url)));
        return buttons;
    }

    private void Decide(Job job, bool isWanted)
    {
        browser.Leave(job.Id);
        _ = work.Run(store => { store.Judge(job.Id, isWanted, Decider.User); });
    }

    /// <summary>Approving clears the application to be sent. It can be taken back until an agent starts sending it.</summary>
    private void Approve(Job job) => _ = work.Run(store =>
    {
        if (job.Progress == JobProgress.Approved) store.TakeBackApproval(job.Id);
        else store.Approve([new(store.Draft(job.Id))]);
    });
}

internal sealed partial class AddJob : Dialog
{
    public bool IsAdded { get; private set; }

    public AddJob(AppModel app) : base(app)
    {
        var (url, title, company, location) = ("", "", "", "");
        Button? add = null;
        void Check() => add!.IsEnabled = url != "" && title != "" && company != "";
        async void Add()
        {
            if (!add!.IsEnabled || !await Work.Run(store => { store.AddJob(url, title, company, location); })) return;
            IsAdded = true;
            Hide();
        }
        add = Ui.Button("Add job", Add, Ui.Kind.Primary).Enabled(false);
        Ask("Add a job",
            Ui.Column(16,
                Fields.Labeled("Web address", changed: text => { url = text; Check(); }), Fields.Labeled("Job title", changed: text => { title = text; Check(); }),
                Fields.Labeled("Company", changed: text => { company = text; Check(); }), Fields.Labeled("Location (optional)", changed: text => location = text)).OnEnter(Add),
            Work.Problem, Work.Guard(Ui.Row(8, add, Ui.Button("Cancel", Hide))));
    }
}
