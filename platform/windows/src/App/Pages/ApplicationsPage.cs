namespace CVScout.Desktop;

/// <summary>What was sent and what came of it, and what waits to be sent.</summary>
internal sealed partial class ApplicationsPage : Grid
{
    private enum List { ToSend, Active, Decided, All }

    private sealed record Everything(Items<Application> Applications, Items<Draft> Drafts);

    private readonly AppModel app;
    private readonly Work work;
    private readonly ContentControl area = new()
    {
        IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
    };
    private readonly Table<Application> table;
    private readonly ToSend toSend;
    private readonly TextBlock empty = Ui.Note("");
    private Tabs<List>? tabs;
    private Everything? all;
    private string search = "";
    private (string By, bool IsDescending) order = ("Applied", true);

    public ApplicationsPage(AppModel app)
    {
        (this.app, work) = (app, new(app));
        toSend = new(app);
        table = new("Applications", application => application.Id, application => $"{application.Title} at {application.Company}", 48)
        {
            Opened = Open, Sorted = SortBy, Menu = application => ContextMenu.Of(("Details…", () => Open(application)), ("Open site", () => Ui.OpenPage(Site(application)))),
        };
        var toolbar = new Grid();
        var problem = new ProblemBox();
        Children.Add(Ui.Down(("auto", Ui.Column(16, problem, work.Problem, toolbar).Inset(0, 0, 0, 16)), ("*", area)));
        Padding = new(24);
        SizeChanged += (_, size) =>
        {
            table.Use(Columns(size.NewSize.Width - 48));
            toSend.Use(size.NewSize.Width - 48);
        };
        _ = new Live<Everything>(this, app, () => db => new(app.Store.Applications(db, ApplicationList.All), app.Store.Drafts(db)), found =>
        {
            all = found;
            if (tabs is null)
            {
                // Opens on what is waiting for the user, if anything is. Then it stays where it is, also when the last one was approved.
                tabs = new("Which applications", found.Drafts.Any(draft => draft.Progress?.IsYours == true) ? List.ToSend : List.Active,
                    Enum.GetValues<List>().Select(list => (list, NameOf(list))), _ => { Show(); app.Window.StopTyping(); });
                var box = new SearchBox("", text => { search = text; Show(); }, app.Window.StopTyping).Wide(280).To(HorizontalAlignment.Right);
                toolbar.Children.Add(Ui.Across(8, ("auto", tabs), ("*", box)));
            }
            tabs.Rename(NameOf);
            Show();
        }, problem);
    }

    private string NameOf(List list)
    {
        var active = all!.Applications.Count(application => application.Outcome.IsActive);
        return list switch
        {
            List.ToSend => $"To send {all.Drafts.Count.Grouped()}",
            List.Active => $"Active {active.Grouped()}",
            List.Decided => $"Decided {(all.Applications.Count - active).Grouped()}",
            _ => $"All {all.Applications.Count.Grouped()}",
        };
    }

    private void Show()
    {
        if (all is null || tabs is null) return;
        var list = tabs.Choice;
        var isSearching = search.Trim() != "";
        if (list == List.ToSend)
        {
            toSend.Show(all.Drafts.Where(draft => draft.Matches(search)).ToItems(), isSearching);
            area.Content = toSend;
            return;
        }
        var rows = all.Applications.Where(application => (list == List.All || application.Outcome.IsActive == (list == List.Active)) && application.Matches(search));
        var sorted = Sorted(rows).ToItems();
        empty.Text = isSearching ? "Nothing matches that search." : list switch
        {
            List.Decided => "No final answers yet.",
            List.Active => "No active applications. When you apply to something, press “I applied” on the Jobs page.",
            _ => "No applications yet. When you apply to something, press “I applied” on the Jobs page.",
        };
        table.ShowSort(order.By, order.IsDescending);
        table.Show(sorted);
        area.Content = sorted.Count == 0 ? empty : table;
    }

    private void SortBy(object column)
    {
        var by = (string)column;
        order = (by, by == order.By ? !order.IsDescending : by != "Job");
        Show();
    }

    private IEnumerable<Application> Sorted(IEnumerable<Application> rows)
    {
        IComparable By(Application application) => order.By switch
        {
            "Job" => application.Company.ToLowerInvariant(),
            "Progress" => application.Stage,
            "Fit" => application.Fit,
            _ => application.AppliedAt,
        };
        return order.IsDescending ? rows.OrderByDescending(By) : rows.OrderBy(By);
    }

    private IEnumerable<Column<Application>> Columns(double width)
    {
        yield return new("Job", "*", application => CompanyAndTitle(application.Company, application.Title)) { Sort = "Job" };
        if (width > 940) yield return new("Applied", "100", application => Ui.Line(application.AppliedAt.Day(app.Store.Now))) { Sort = "Applied" };
        if (width > 860) yield return new("Progress", "134", application => Marks.Progress(application.Stage, application.Outcome)) { Sort = "Progress" };
        yield return new("Got to", "150", application => new Picker<Stage>($"How far {application.Company} got", application.Stage,
            Enum.GetValues<Stage>().Select(stage => (stage, stage.Label)), stage => Change(store => store.ChangeApplication(application.Id, stage: stage)))
            .To(HorizontalAlignment.Stretch));
        yield return new("Result", "150", application => new Picker<Outcome>($"Result at {application.Company}", application.Outcome,
            application.Stage.Outcomes.Select(outcome => (outcome, outcome.Label)), outcome => Change(store => store.ChangeApplication(application.Id, outcome: outcome)))
            .To(HorizontalAlignment.Stretch));
        if (width > 1080) yield return new("Fit", "84", application => Marks.Fit(application.Fit)) { Sort = "Fit" };
        yield return new("", "160", application => Ui.Row(6, Ui.Outside("Open site", Site(application)), Ui.Small("Details", () => Open(application)))) { IsNumber = true };
    }

    public static StackPanel CompanyAndTitle(string company, string title) =>
        Ui.Column(1, Ui.Line(company, Look.Ink, 13, isBold: true), Ui.Line(title, Look.Muted, 11));

    private static string Site(Application application) => application.ApplyUrl ?? application.Url;

    private void Open(Application application) => _ = new ApplicationDialog(app, application).Open();

    private void Change(Action<Store> change) => _ = work.Run(change);
}

/// <summary>What a right click on a row offers.</summary>
internal static class ContextMenu
{
    /// <param name="items">Without a name it's a line between others, and without something to do it's gray.</param>
    public static MenuFlyout Of(params ReadOnlySpan<(string Name, Action? Action)> items)
    {
        var menu = new MenuFlyout();
        foreach (var (name, action) in items)
        {
            if (name == "")
            {
                menu.Items.Add(new MenuFlyoutSeparator());
                continue;
            }
            var item = new MenuFlyoutItem { Text = name, IsEnabled = action is not null, FontFamily = Look.Mono, FontSize = 12 };
            item.Click += (_, _) => action?.Invoke();
            menu.Items.Add(item);
        }
        return menu;
    }
}

/// <summary>Applications an agent prepared. Nothing is sent until it's approved here.</summary>
internal sealed partial class ToSend : Grid
{
    private readonly AppModel app;
    private readonly Work work;
    private readonly Table<Draft> table;
    private readonly TextBlock text = Ui.Note("").Middle();
    private readonly TextBlock approveName = Ui.Label("");
    private readonly Button approve;
    private readonly HashSet<long> skipped = [];
    private Items<Draft> found = [], drafts = [];
    private bool isSearching;
    private Attention? attention;

    /// <summary>Without a column, the best matches come first.</summary>
    private (string? By, bool IsDescending) order;

    public ToSend(AppModel app)
    {
        (this.app, work) = (app, new(app));
        table = new("Applications to send", draft => draft.JobId, draft => $"{draft.Title} at {draft.Company}", 48)
        {
            Opened = Open, Sorted = SortBy, Menu = draft => ContextMenu.Of(("Look…", () => Open(draft)), ("Open form", () => Ui.OpenPage(draft.FormUrl))),
        };
        approve = Ui.Button("Approve", Approve, Ui.Kind.Primary);
        approveName = (TextBlock)approve.Content;
        work.Changed += ShowButton;
        var filter = AttentionFilter.Of(null, chosen => { attention = chosen; Show(); });
        Children.Add(Ui.Down(("auto", Ui.Across(16, ("*", text), ("auto", filter), ("auto", approve)).Inset(0, 0, 0, 16)), ("auto", work.Problem), ("*", table)));
    }

    private Items<Draft> Chosen => drafts.Where(draft => draft.Progress == JobProgress.ToApprove && !skipped.Contains(draft.JobId)).ToItems();

    public void Show(Items<Draft> found, bool isSearching)
    {
        (this.found, this.isSearching) = (found, isSearching);
        Show();
    }

    private void Show()
    {
        var shown = found.Where(draft => attention is null || draft.Attention == attention);
        IComparable By(Draft draft) => order.By switch { "Job" => draft.Company.ToLowerInvariant(), "Fit" => draft.Fit, _ => draft.Standing };
        drafts = (order.By is null ? shown : order.IsDescending ? shown.OrderByDescending(By) : shown.OrderBy(By)).ToItems();
        text.Text = attention is not null
            ? drafts.Count > 0 ? "The filter hides everything else that’s waiting to be sent." : "No application matches that search and filter."
            : drafts.Count > 0
            ? drafts.Any(draft => draft.Progress == JobProgress.ToApprove)
                ? "Look through these and untick any you don’t want. An agent sends the approved ones on its next run."
                : "Nothing is waiting for your approval right now."
            : isSearching ? "Nothing matches that search."
            : "Nothing is waiting to be sent. Applications an agent has prepared show up here for your approval.";
        table.ShowSort(order.By, order.IsDescending);
        table.Show(drafts.Count > 0);
        table.Show(drafts);
        ShowButton();
    }

    /// <summary>A third time on the same column goes back to the best matches first. Fit starts from the best.</summary>
    private void SortBy(object column)
    {
        var by = (string)column;
        var startsDown = by == "Fit";
        order = by != order.By ? (by, startsDown) : order.IsDescending == startsDown ? (by, !startsDown) : (null, false);
        Show();
    }

    private void ShowButton()
    {
        var name = $"Approve {Chosen.Count.Grouped()}";
        approveName.Text = name.ToUpperInvariant();
        approve.Named(name).IsEnabled = Chosen.Count > 0 && !work.IsBusy;
        approve.Show(drafts.Any(draft => draft.Progress == JobProgress.ToApprove));
    }

    public void Use(double width) => table.Use(Columns(width));

    private IEnumerable<Column<Draft>> Columns(double width)
    {
        yield return new("", "24", draft => draft.Progress == JobProgress.ToApprove ? Include(draft) : new Border());
        yield return new("Job", "*", draft => ApplicationsPage.CompanyAndTitle(draft.Company, draft.Title)) { Sort = "Job" };
        yield return new("Progress", "168", draft => draft.Progress is { } progress ? Marks.Progress(progress, draft.Attention) : new Border()) { Sort = "Progress" };
        yield return new("Left to do", "*", draft => Ui.Line(draft.LeftToDo));
        if (width > 860) yield return new("Fit", "84", draft => Marks.Fit(draft.Fit)) { Sort = "Fit" };
        yield return new("", "140", draft =>
            Ui.Row(6, draft.Resume is { } file ? JobView.OpenResume(app, "Resume", file) : null, Ui.Small("Look", () => Open(draft)))) { IsNumber = true };
    }

    private CheckBox Include(Draft draft)
    {
        var check = Fields.Check("", !skipped.Contains(draft.JobId), isIncluded =>
        {
            if (isIncluded) skipped.Remove(draft.JobId); else skipped.Add(draft.JobId);
            ShowButton();
        });
        return check.Named($"Include {draft.Title} at {draft.Company}");
    }

    private void Open(Draft draft) => _ = new DraftDialog(app, draft).Open();

    private void Approve()
    {
        var chosen = Chosen.Select(draft => new ShownDraft(draft)).ToItems();
        _ = work.Run(store => store.Approve(chosen));
    }
}

/// <summary>What happened with an application, and what the user can correct.</summary>
internal sealed partial class ApplicationDialog : Dialog
{
    private readonly Application application;
    private readonly Grid resumePlace = new();
    private readonly Grid buttonPlace = new();
    private readonly TextBlock warning = Ui.Note("This deletes the application with its history and notes. The job goes back to where it was before.");
    private DateTimeOffset appliedAt;
    private string? resume;
    private string notes;

    public ApplicationDialog(AppModel app, Application application) : base(app)
    {
        this.application = application;
        (appliedAt, resume, notes) = (application.AppliedAt, application.Resume, application.Notes);
        var date = new CalendarDatePicker
        {
            Date = application.AppliedAt.ToLocalTime(), MaxDate = DateTimeOffset.Now, FontFamily = Look.Mono, Height = 35, CornerRadius = new(6),
            DateFormat = "{month.abbreviated} {day.integer}, {year.full}",
        }.Named("Applied on");
        date.DateChanged += (_, change) => appliedAt = change.NewDate ?? application.AppliedAt;
        Ask(application.Company, Ui.Text(application.Title), JobView.Facts(application.Place, application.Pay), Ui.Outside("View posting", application.Url).To(HorizontalAlignment.Left),
            Ui.Rule(), History(), Ui.Rule(), Fields.Labeled("Applied on", date), resumePlace,
            Fields.Labeled("Notes", Fields.Box("Notes", notes, text => notes = text, lines: 4, most: 10)), Work.Problem, Work.Guard(buttonPlace), warning);
        ShowButtons(isRemoving: false);
        ShowResumes();
    }

    private StackPanel History()
    {
        var history = Ui.Column(10);
        foreach (var step in application.Events)
        {
            var mark = Marks.Octagon(14, Marks.IsAlive(step.Outcome) ? Look.Brand : Look.CellOver);
            mark.VerticalAlignment = VerticalAlignment.Center;
            history.Children.Add(Ui.Across(12, ("auto", mark),
                ("*", Ui.Text(step.Stage.Label + (step.Outcome == Outcome.NoResponse ? "" : $" · {step.Outcome.Label}"))), ("auto", Ui.Note(step.At.Day(App.Store.Now)))));
        }
        return history;
    }

    private async void ShowResumes()
    {
        var files = await Task.Run(() => App.Store.ResumeFiles().Select(file => file.Name).ToItems());
        var choices = files.Prepend(application.Resume).OfType<string>().Distinct().ToItems();
        if (choices.Count == 0) return;
        // The folder says which job it was for, and its last part is a number.
        static string Name(string file) => file.Split('/')[0];
        IEnumerable<(string?, string)> named = choices.Select(file => ((string?)file, Name(file)));
        Picker<string?>? picker = null;
        picker = new("Resume sent", resume, application.Resume is null ? named.Prepend((null, "Not recorded")) : named, file => { resume = file; Place(); });
        void Place()
        {
            (picker!.Parent as Panel)?.Children.Remove(picker);
            var row = Ui.Row(8, picker, resume is null ? null : JobView.OpenResume(App, "Open", resume, (name, action) => Ui.Button(name, action)));
            resumePlace.Only(Fields.Labeled("Resume sent", row));
        }
        Place();
    }

    private void ShowButtons(bool isRemoving)
    {
        warning.Show(isRemoving);
        var remove = isRemoving
            ? Ui.Row(8, Ui.Button("Remove it", () => Finish(store => store.RemoveApplication(application.Id)), Ui.Kind.Danger), Ui.Button("Keep it", () => ShowButtons(false)))
            : Ui.Row(8, Ui.Button("I didn’t apply", () => ShowButtons(true)));
        buttonPlace.Only(Ui.Across(8, ("auto", Ui.Button("Save", Save, Ui.Kind.Primary)), ("auto", Ui.Button("Cancel", Hide)), ("*", remove.To(HorizontalAlignment.Right))));
    }

    private void Save()
    {
        var (day, before) = (appliedAt.ToLocalTime().Date, application.AppliedAt.ToLocalTime().Date);
        // Noon, so the day stays the same in other time zones.
        var noon = new DateTimeOffset(day.AddHours(12));
        DateTimeOffset? changed = day == before ? null : noon < App.Store.Now ? noon : App.Store.Now;
        Finish(store => store.ChangeApplication(application.Id, notes: notes, resume: resume, appliedAt: changed));
    }
}
