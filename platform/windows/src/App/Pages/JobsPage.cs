using Windows.System;

namespace CVScout.Desktop;

/// <summary>Where every job is, from being found to an offer. The jobs of a circle show below it.</summary>
internal sealed partial class JobsPage : Grid, IHearsKeys
{
    private readonly AppModel app;
    private readonly JobBrowser browser = new();
    private readonly Pipeline pipeline;
    private readonly FrameworkElement line = Ui.Rule();
    private readonly RowDefinition above = new(), below = new();
    private StageJobs? jobs;

    public JobsPage(AppModel app)
    {
        this.app = app;
        pipeline = new(stage => Open(stage == browser.Stage ? null : stage));
        var problem = new ProblemBox();
        _ = new Live<StageCounts>(this, app, () => app.Store.JobsPerStage, pipeline.Show, problem);

        RowDefinitions.Add(above);
        RowDefinitions.Add(new() { Height = GridLength.Auto });
        RowDefinitions.Add(below);
        SetRow(line, 1);
        Children.Add(Ui.Down(("auto", problem.Inset(20, 0, 20, 0)), ("*", pipeline)));
        Children.Add(line);
        SizeChanged += (_, _) => Divide();
        Divide();
    }

    /// <summary>Opens the jobs of a circle, or closes them.</summary>
    private void Open(JobStage? stage)
    {
        browser.Open(stage);
        if (jobs is not null) Children.Remove(jobs);
        jobs = stage is null ? null : new(app, browser, Open);
        if (jobs is not null)
        {
            SetRow(jobs, 2);
            Children.Add(jobs);
        }
        pipeline.Mark(stage);
        Divide();
        app.Window.StopTyping();
    }

    private void Divide()
    {
        line.Show(jobs is not null);
        var rest = new GridLength(1, GridUnitType.Star);
        above.Height = jobs is null ? rest : new(Math.Clamp(ActualHeight * 0.36, 276, 340));
        below.Height = jobs is null ? new(0) : rest;
    }

    /// <summary>Escape closes the list. The other keys are for its jobs.</summary>
    public bool Press(VirtualKey key)
    {
        if (jobs is null) return false;
        if (key != VirtualKey.Escape) return jobs.Press(key);
        Open(null);
        return true;
    }
}

/// <summary>The jobs of one circle, as many as fit in the window, with the picked one next to them.</summary>
internal sealed partial class StageJobs : Grid
{
    private const double RowHeight = 32;

    private readonly AppModel app;
    private readonly Work work;
    private readonly JobBrowser browser;
    private readonly JobStage stage;
    private readonly Action<JobStage?> open;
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

    public StageJobs(AppModel app, JobBrowser browser, Action<JobStage?> open)
    {
        (this.app, this.browser, this.open, work, stage) = (app, browser, open, new(app), browser.Stage!.Value);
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
            ("auto", Ui.Column(12, Toolbar(), work.Problem, problem).Inset(20, 12, 20, 12)), ("auto", Ui.Rule()), ("*", area), ("auto", Ui.Rule()), ("auto", pager));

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

    private Grid Toolbar()
    {
        async void Add()
        {
            var form = new AddJob(app);
            await form.Open();
            // Nobody has rated a job that was just added, so that's where it shows up.
            if (form.IsAdded) open(JobStage.Found);
        }
        var which = new Picker<JobList>("Which jobs", browser.List,
            [(JobList.All, "All"), (JobList.New, "To review"), (JobList.Held, "Held"), (JobList.Accepted, "Interested")], list => Change(() => browser.NarrowTo(list)));
        var remote = new Picker<bool?>("Remote", browser.Remote, [(null, "Remote or not"), (true, "Remote: yes"), (false, "Remote: no")],
            isRemote => Change(() => browser.Remote = isRemote));
        var (add, plus) = (Ui.Button("Add a job", Add), Ui.Icon("\uE710", "Add a job", "Add a job", Add));
        var toolbar = Ui.Across(8,
            ("*", new SearchBox(browser.Search, text => Change(() => browser.Search = text), app.Window.StopTyping)),
            ("auto", stage.IsBeforeResume ? which : null),
            ("auto", stage == JobStage.NeedsAttention ? AttentionFilter.Of(browser.Attention, attention => Change(() => browser.Attention = attention)) : null), ("auto", remote), ("auto", add), ("auto", plus),
            ("auto", Ui.Icon("\uE711", "Close the list", "Close the list", () => open(null))));
        toolbar.SizeChanged += (_, size) =>
        {
            add.Show(stage == JobStage.Found && size.NewSize.Width > 600);
            plus.Show(stage == JobStage.Found && size.NewSize.Width <= 600);
        };
        return toolbar;
    }

    /// <summary>Moves through the jobs. What isn't here yet is read.</summary>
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
        var hasProgress = stage.IsUnderway;
        static Column<Job> Column(JobSort sort, string name, string width, Func<Job, FrameworkElement> cell, bool isNumber = false) =>
            new(name, width, cell) { Sort = sort, IsNumber = isNumber };
        static TextBlock Text(string? text) => Ui.Line(text ?? "", Look.Muted);

        yield return Column(JobSort.Title, "Title", "*", job => Ui.Line(job.Title, Look.Ink));
        yield return Column(JobSort.Company, "Company", width > 620 ? "120" : "108", job => Text(job.Company));
        if (width > 760) yield return Column(JobSort.Location, "Location", $"{(int)(width * 0.16)}", job => Text(job.Location));
        if (width > (hasProgress ? 1060 : 900)) yield return Column(JobSort.Workplace, "Mode", "76", job => Text(job.WorkMode));
        if (width > (hasProgress ? 760 : 620)) yield return Column(JobSort.Pay, "Pay", "104", job => Text(job.Pay), isNumber: true);
        if (width > (hasProgress ? 960 : 820)) yield return Column(JobSort.Posted, "Posted", "96", job => Text(job.PostedAt?.Ago(app.Store.Now)), isNumber: true);
        // The job next to the list shows the fit too.
        if (width > 620 || !hasProgress) yield return Column(JobSort.Fit, "Fit", "84", job => Marks.Fit(job.Fit, job.FitReason));
        if (hasProgress) yield return Column(JobSort.Progress, "Progress", stage == JobStage.NeedsAttention ? "168" : "108",
            job => job.Progress is { } progress ? Marks.Progress(progress, job.Attention) : Text(null));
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

    private string Empty => (browser.Search != "" || browser.Remote is not null || browser.Attention is not null, browser.List) switch
    {
        (true, _) => "No job matches that search and filter.",
        (_, JobList.New) => "Nothing to review here.",
        (_, JobList.Held) => "Nothing is held back here. “To review” shows twelve jobs per company, and any others are held until it’s their turn.",
        (_, JobList.Accepted) => "None of the jobs here have been picked yet.",
        _ => stage.WhenEmpty,
    };

    // Deciding

    private StackPanel Buttons(Job job)
    {
        var buttons = Ui.Row(2);
        if (job.ApplicationId is null)
        {
            if (job.Status != JobStatus.Accepted)
            {
                buttons.Children.Add(Ui.Icon("\uE8E1", "I’m interested: make its resume sooner", $"Interested in {job.Title}", () => Decide(job, true)));
            }
            else if (stage.IsBeforeResume)
            {
                var picked = new FontIcon { Glyph = "\uE8E1", FontFamily = Look.Icons, FontSize = 14, Foreground = Look.Brand, Width = 26, Height = 26 };
                buttons.Children.Add(picked.Named($"{job.Title} is picked").Tip("Picked, so its resume is made sooner"));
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
        else
        {
            buttons.Children.Add(JobView.OpenResume(app, $"View the resume sent for {job.Title}", job.SentResume ?? "", (name, view) =>
                Ui.Icon("\uE8A5", job.SentResume is null ? "No resume was recorded for this application" : "View the resume you sent", name, view))
                .Enabled(job.SentResume is not null));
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
