namespace CVScout.Desktop;

/// <summary>The sites that jobs come from.</summary>
internal sealed partial class SourcesPage : Grid
{
    private readonly AppModel app;
    private readonly Work work;
    private readonly Table<Source> table;
    private readonly TextBlock empty = Ui.Note("");
    private readonly TextBlock counted = Ui.Label("");
    private readonly Grid toolbar = new();
    private readonly Picker<SourceKind?> kinds;
    private readonly Picker<string?> readers;
    private readonly Picker<string?> industries;
    private readonly SearchBox searchBox;
    private readonly StackPanel buttons;
    private Items<Source>? all;
    private SourceFilter filter = new();
    private SourceOrder order = new(SourceColumn.Name);
    private bool? isNarrow;

    public SourcesPage(AppModel app)
    {
        (this.app, work) = (app, new(app));
        table = new("Sources", source => source.Id, source => source.Name, 48)
        {
            Opened = Edit, Menu = Offer, Sorted = column => { order = order.Clicked((SourceColumn)column); Show(); },
        };
        kinds = new("Type", null, [(null, "All types")], kind => { filter = filter with { Kind = kind }; Show(); });
        readers = new("Read by", null, [(null, "Read by anyone")], reader => { filter = filter with { ReadBy = reader }; Show(); });
        industries = new("Industry", null, [(null, "Any industry")], industry => { filter = filter with { Industry = industry }; Show(); });
        searchBox = new("", text => { filter = filter with { Search = text }; Show(); }, app.Window.StopTyping);
        buttons = Ui.Row(8, Ui.Button("Check all", () => Change(store => store.RequestCheck())), Ui.Button("Add source", () => _ = new SourceDialog(app, null).Open()));

        var problem = new ProblemBox();
        Padding = new(24);
        Children.Add(Ui.Down(("auto", Ui.Column(16, problem, work.Problem, toolbar).Inset(0, 0, 0, 16)), ("*", new Grid { Children = { table, empty } })));
        SizeChanged += (_, size) =>
        {
            table.Use(Columns(size.NewSize.Width - 48));
            Arrange(size.NewSize.Width - 48 < 1050);
        };
        _ = new Live<Items<Source>>(this, app, () => app.Store.Sources, found =>
        {
            all = found;
            filter = filter.Without(found);
            Show();
        }, problem);
    }

    /// <summary>In a small window the toolbar takes two rows.</summary>
    private void Arrange(bool isSmall)
    {
        if (isNarrow == isSmall) return;
        isNarrow = isSmall;
        foreach (var part in new FrameworkElement[] { counted, kinds, readers, industries, searchBox, buttons }) (part.Parent as Panel)?.Children.Remove(part);
        toolbar.Only(isSmall
            ? Ui.Column(8, Ui.Across(8, ("*", counted), ("auto", buttons)), Ui.Across(8, ("auto", kinds), ("auto", readers), ("auto", industries), ("*", searchBox)))
            : Ui.Across(8, ("*", counted), ("auto", kinds), ("auto", readers), ("auto", industries), ("280", searchBox), ("auto", buttons)));
    }

    private void Show()
    {
        if (all is null) return;
        var rows = filter.Of(all);
        var text = rows.Count == all.Count ? all.Count.Of("source") : $"{rows.Count.Grouped()} of {all.Count.Of("source")}";
        counted.Named(text).Text = text.ToUpperInvariant();
        kinds.Set(filter.Kind,
        [
            (null, "All types"), (SourceKind.Company, $"Companies ({all.Count(source => source.Kind == SourceKind.Company).Grouped()})"),
            (SourceKind.Board, $"Job boards ({all.Count(source => source.Kind == SourceKind.Board).Grouped()})"),
        ]);
        readers.Set(filter.ReadBy, Choices(all.Select(source => source.ReadBy), "Read by anyone"));
        industries.Set(filter.Industry, Choices(all.Select(source => source.Industry).OfType<string>(), "Any industry"));
        empty.Text = all.Count == 0
            ? "No sources yet. Your agent adds them with you during the set-up, or press “Add source”." : "No source matches that search and filter.";
        empty.Show(rows.Count == 0);
        table.Show(rows.Count > 0);
        table.ShowSort(order.Column, order.IsDescending);
        table.Show(rows.Order(order).ToItems());
    }

    private static IEnumerable<(string?, string)> Choices(IEnumerable<string> values, string any) =>
        values.CountBy(value => value).OrderBy(pair => pair.Key, StringComparer.Ordinal).Select(pair => ((string?)pair.Key, $"{Capital(pair.Key)} ({pair.Value.Grouped()})"))
            .Prepend((null, any));

    private static string Capital(string text) => text == "" ? "" : char.ToUpperInvariant(text[0]) + text[1..];

    private IEnumerable<Column<Source>> Columns(double width)
    {
        static T Faded<T>(Source source, T cell) where T : UIElement
        {
            cell.Opacity = source.Enabled ? 1 : 0.5;
            return cell;
        }
        static TextBlock Text(Source source, string text) => Faded(source, Ui.Line(text));

        yield return new("Site", "*", source =>
        {
            var address = Ui.Bare(Ui.Line(source.ShortUrl, null, 11), $"Open {source.ShortUrl}", () => Ui.OpenPage(source.Url)).To(HorizontalAlignment.Left).Tip(source.Url);
            address.CornerRadius = new(3);
            return Faded(source, Ui.Column(1, Ui.Line(source.Name, Look.Ink, 13, isBold: true), address));
        }) { Sort = SourceColumn.Name };
        if (width > 860) yield return new("Type", "90", source => Text(source, source.KindName)) { Sort = SourceColumn.Kind };
        if (width > 1100) yield return new("Industry", "130", source => Text(source, Capital(source.Industry ?? ""))) { Sort = SourceColumn.Industry };
        if (width > 1000) yield return new("Read by", "150", source => Text(source, source.ReadBy)) { Sort = SourceColumn.ReadBy };
        yield return new("Last checked", width > 1300 ? "240" : "185", source => Ui.Column(1, Text(source, State(source)),
            source.LastError is { } problem ? Ui.Line(problem, Look.Danger, 11).Tip(problem) : null)) { Sort = SourceColumn.Checked };
        yield return new("Matches", "84", source => Text(source, source.OpenJobs.Grouped())) { Sort = SourceColumn.Matches, IsNumber = true };
        yield return new("", "210", source => Ui.Row(6, Ui.Small("Check", () => Check(source)).Enabled(CanCheck(source)),
            Ui.Small(source.Enabled ? "Pause" : "Turn on", () => Turn(source)), Ui.Small("Edit", () => Edit(source)))) { IsNumber = true };
    }

    private MenuFlyout Offer(Source source) => ContextMenu.Of(
        ("Check now", CanCheck(source) ? () => Check(source) : null), (source.Enabled ? "Pause" : "Turn on", () => Turn(source)), ("Edit…", () => Edit(source)),
        ("", null), ("Copy address", () => Copyable.Copy(source.Url)));

    private string State(Source source) => source switch
    {
        { Enabled: false } => "Paused",
        { AwaitsFinder: true } => "Waiting for the finder",
        { CheckRequested: true } => "Waiting for an agent",
        _ => source.LastCheckedAt?.Ago(app.Store.Now) ?? "Not yet",
    };

    private static bool CanCheck(Source source) => source is { Enabled: true, CheckRequested: false };

    private void Check(Source source) => Change(store => store.RequestCheck(source.Id));

    private void Turn(Source source) => Change(store => store.ChangeSource(source.Id, new() { Enabled = !source.Enabled }));

    private void Edit(Source source) => _ = new SourceDialog(app, source).Open();

    private void Change(Action<Store> change) => _ = work.Run(change);
}

/// <summary>Adds a site, or changes one.</summary>
internal sealed partial class SourceDialog : Dialog
{
    private readonly Source? source;
    private readonly Grid buttonPlace = new();
    private readonly TextBlock comfort = Ui.Note("Jobs already found on this site stay.");
    private string url;
    private string name;
    private SourceKind? kind;
    private string industry;
    private bool isForAgent;

    public SourceDialog(AppModel app, Source? source) : base(app)
    {
        this.source = source;
        (url, name, kind, industry, isForAgent) = (source?.Url ?? "", source?.Name ?? "", source?.Kind, source?.Industry ?? "", source?.Reader == SourceReader.Agent);
        IEnumerable<(SourceKind?, string)> choices = [(SourceKind.Company, "Company: its own jobs"), (SourceKind.Board, "Job board: jobs from many companies")];
        var fields = Ui.Column(16,
            Fields.Labeled("Address of a job site or careers page", url, text => { url = text; ShowButtons(false); }),
            Fields.Labeled(source is null ? "Name (optional)" : "Name", name, text => name = text)).OnEnter(Save);
        Ask(source is null ? "Add a source" : "Edit source", fields,
            Fields.Labeled("Type", new Picker<SourceKind?>("Type", kind, source is null ? choices.Prepend((null, "Work it out from the address")) : choices, value => kind = value)),
            source is null
                ? Ui.Note("Sites with a public feed are read automatically every few hours. Your scheduled find-jobs agent browses the rest.")
                : Fields.Labeled("Industry (its jobs come up a little earlier)", industry, text => industry = text),
            source is null ? null : Fields.Labeled("Read by", new Picker<bool>("Read by", isForAgent, [(false, "Public feed, if it has one"), (true, "AI agent")], value => isForAgent = value)),
            Work.Problem, Work.Guard(buttonPlace), comfort);
        ShowButtons(false);
    }

    private void ShowButtons(bool isRemoving)
    {
        comfort.Show(isRemoving);
        var remove = source is null ? new Grid() : (FrameworkElement)(isRemoving
            ? Ui.Row(8, Ui.Button("Remove it", () => Finish(store => store.RemoveSource(source.Id)), Ui.Kind.Danger), Ui.Button("Keep it", () => ShowButtons(false)))
            : Ui.Button("Remove", () => ShowButtons(true)));
        buttonPlace.Only(Ui.Across(8, ("auto", Ui.Button(source is null ? "Add source" : "Save", Save, Ui.Kind.Primary).Enabled(url != "")),
            ("auto", Ui.Button("Cancel", Hide)), ("*", remove.To(HorizontalAlignment.Right))));
    }

    private void Save()
    {
        if (url == "") return;
        if (source is null)
        {
            Finish(store => store.AddSource(url, name, kind));
            return;
        }
        // Only when it changed, because the finder then looks for a feed again.
        SourceReader? reader = isForAgent == (source.Reader == SourceReader.Agent) ? null : isForAgent ? SourceReader.Agent : SourceReader.Detect;
        Finish(store => store.ChangeSource(source.Id, new() { Name = name, Url = url, Industry = industry, Kind = kind, Reader = reader }));
    }
}
