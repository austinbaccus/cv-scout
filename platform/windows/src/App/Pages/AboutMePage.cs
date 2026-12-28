using Microsoft.UI.Text;
using Microsoft.UI.Xaml.Documents;
using Windows.System;

namespace CVScout.Desktop;

/// <summary>What the user is looking for, next to what their agents know about them.</summary>
internal sealed partial class AboutMePage : Grid
{
    public AboutMePage(AppModel app)
    {
        var preferences = new Preferences(app);
        var column = new ColumnDefinition();
        ColumnDefinitions.Add(column);
        ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        ColumnDefinitions.Add(new());
        foreach (var (place, part) in new FrameworkElement[] { preferences, Ui.UprightRule(), new DocumentsPanel(app) }.Index())
        {
            SetColumn(part, place);
            Children.Add(part);
        }
        SizeChanged += (_, size) => column.Width = new(Math.Clamp(size.NewSize.Width * 0.38, 320, 500));
    }
}

// What the user is looking for

internal sealed partial class Preferences : Grid
{
    private readonly AppModel app;
    private readonly Work work;
    private readonly StackPanel parts = Ui.Column(0);
    private readonly TextBlock state = Ui.Note("").Middle();
    private readonly Button save;
    private Profile? saved;
    private ProfileForm? form;
    private bool isDone;

    public Preferences(AppModel app)
    {
        (this.app, work) = (app, new(app));
        save = Ui.Button("Save", Save, Ui.Kind.Primary).Tip("Ctrl+S").Enabled(false);
        work.Changed += ShowState;
        var problem = new ProblemBox().Inset(24);
        var foot = Ui.Column(12, work.Problem, Ui.Across(8, ("*", state), ("auto", save)));
        foot.Padding = new(24, 16, 24, 16);
        Children.Add(Ui.Down(("auto", problem), ("*", Ui.Scrolling(parts)), ("auto", Ui.Rule()), ("auto", foot)));
        _ = new Live<Profile>(this, app, () => app.Store.Profile, found =>
        {
            // An agent or an import can change it too. What the user is typing stays.
            var isUntouched = saved is null || form == new ProfileForm(saved);
            saved = found;
            if (isUntouched) Start(found);
            ShowState();
        }, problem);
        this.OnKey(VirtualKey.S, VirtualKeyModifiers.Control, Save);
    }

    private void Start(Profile profile)
    {
        form = new(profile);
        parts.Children.Clear();
        foreach (var part in Parts(form)) parts.Children.Add(part);
    }

    private void Change(Func<ProfileForm, ProfileForm> change)
    {
        form = change(form!);
        ShowState();
    }

    private bool IsChanged => saved is not null && form != new ProfileForm(saved);

    private void ShowState()
    {
        state.Text = IsChanged ? "Not saved yet" : isDone ? "Saved" : "";
        save.IsEnabled = IsChanged && !work.IsBusy;
    }

    private async void Save()
    {
        if (!save.IsEnabled || form is not { } wanted) return;
        if (await work.Run(store => store.ChangeProfile(_ => wanted.Profile())) is not (true, { } tidied)) return;
        // The form starts again from what was saved, because that's tidied up.
        (saved, isDone) = (tidied, true);
        Start(tidied);
        ShowState();
    }

    private IEnumerable<UIElement> Parts(ProfileForm start)
    {
        yield return Part("Job titles",
            Box("One per line", start.JobTitles, text => form => form with { JobTitles = text }),
            Ui.Note("The finder keeps postings whose title has all the words of one of these. Leave it empty for software and AI engineering jobs."));

        var companies = Ui.Note("");
        void ShowCompanies() => companies.Text = form!.FindCompanies
            ? "The finder looks through thousands of company job boards and adds those that fit to your sources." : "Only the sites on your Sources page are read.";
        ShowCompanies();
        yield return Part("Companies",
            Fields.Check("Add companies that have a matching job", start.FindCompanies, isOn => { Change(form => form with { FindCompanies = isOn }); ShowCompanies(); }), companies,
            Box("Industries you like most, one per line", start.Industries, text => form => form with { Industries = text }),
            Ui.Note("Their jobs come earlier. Set a site’s industry on the Sources page."));

        yield return Part("Pay",
            Ui.Across(16, ("*", Field("Lowest per year, $", start.PayMin, text => form => form with { PayMin = text })),
                ("*", Field("Highest per year, $", start.PayMax, text => form => form with { PayMax = text }))),
            Ui.Note("Jobs that pay less than the lowest are rejected."),
            Field("Desired salary on forms, $", start.DesiredSalary, text => form => form with { DesiredSalary = text }),
            Ui.Note("Used when a posting gives no range. Otherwise the answer is the middle of the range."));

        var where = Ui.Row(24);
        foreach (var workplace in Enum.GetValues<Workplace>())
            where.Children.Add(Fields.Check(workplace.Label, start.Workplaces.Contains(workplace), isOn => Change(form => form.With(workplace, isOn))));
        var anywhere = Ui.Note("");
        void ShowAnywhere() => anywhere.Text = form!.AnywhereInUs
            ? "Preferred places come first in the queue. The rest of the US still counts." : "On-site and hybrid jobs outside your preferred places are rejected.";
        ShowAnywhere();
        yield return Part("Where", where, Places(),
            Fields.Check("Rank remote jobs as preferred", start.PreferRemote, isOn => Change(form => form with { PreferRemote = isOn })),
            Fields.Check("Accept jobs anywhere in the US", start.AnywhereInUs, isOn => { Change(form => form with { AnywhereInUs = isOn }); ShowAnywhere(); }), anywhere);

        yield return Part("Years of experience asked for", Ui.Across(16, ("*", Field("From", start.YearsMin, text => form => form with { YearsMin = text })),
            ("*", Field("To", start.YearsMax, text => form => form with { YearsMax = text }))));
        yield return Part("Anything else",
            Fields.Box("Notes for the agents", start.Notes, text => Change(form => form with { Notes = text }), lines: 4, most: 12),
            Ui.Note("Agents read this when they review jobs. For example: no crypto companies."));
    }

    private static Grid Part(string title, params ReadOnlySpan<UIElement?> parts) => new()
    {
        Padding = new(24), BorderBrush = Look.Hairline, BorderThickness = new(0, 0, 0, 1), Children = { Ui.Column(16, [Ui.Heading(title), .. parts]) },
    };

    private StackPanel Field(string label, string text, Func<string, Func<ProfileForm, ProfileForm>> change) => Fields.Labeled(label, text, typed => Change(change(typed)));

    private StackPanel Box(string label, string text, Func<string, Func<ProfileForm, ProfileForm>> change) =>
        Fields.Labeled(label, Fields.Box(label, text, typed => Change(change(typed)), lines: 3, most: 12));

    private StackPanel Places()
    {
        var places = Ui.Flow();
        TextBox? field = null;
        void Show()
        {
            places.Children.Clear();
            foreach (var place in form!.Places)
            {
                var remove = Ui.Icon("\uE711", $"Remove {place}", $"Remove {place}", () => { Change(form => form.RemovePlace(place)); Show(); });
                ((FontIcon)remove.Content).FontSize = 9;
                (remove.Width, remove.Height) = (20, 20);
                var chip = Ui.Box(Ui.Row(4, Ui.Line(place), remove), Look.BorderSoft, padding: 0);
                (chip.Height, chip.Padding) = (27, new(10, 0, 4, 0));
                places.Children.Add(chip);
            }
            places.Show(form.Places.Count > 0);
        }
        void Add()
        {
            Change(form => form.AddPlace());
            field!.Text = form!.NewPlace;
            Show();
        }
        field = Fields.Text("Add a place", "", text => Change(form => form with { NewPlace = text }), hint: "City, state").OnEnter(Add);
        Show();
        return Ui.Column(8, Ui.Label("Preferred places"), places, Ui.Across(8, ("*", field), ("auto", Ui.Button("Add", Add))));
    }
}

// Documents

internal sealed partial class DocumentsPanel : Grid
{
    /// <param name="Blocks">null when it isn't written yet.</param>
    private sealed record Written(PersonalDocument Document, Items<MarkdownBlock>? Blocks);

    public DocumentsPanel(AppModel app)
    {
        var place = new Grid();
        var problem = new ProblemBox().Inset(24);
        Live<Written>? live = null;
        var tabs = new Tabs<PersonalDocument>("Which document", PersonalDocument.Experience,
            [(PersonalDocument.Experience, "Experience"), (PersonalDocument.ApplicationAnswers, "Form answers"), (PersonalDocument.RelevantJobs, "Relevant jobs")], _ => live!.Refresh());
        live = new Live<Written>(this, app, () =>
        {
            var document = tabs.Choice;
            return db => new(document, app.Store.MissingDocuments(db).Contains(document) ? null : MarkdownBlock.Blocks(app.Store.Document(db, document)));
        }, written => place.Only(written.Blocks is { } blocks ? new MarkdownView(blocks, $"To change this, tell your agent. For example: “In cv-scout, {Example(written.Document)}.”") : Missing()), problem);

        var head = Ui.Flow(tabs, new ProfileTransfer(app));
        Children.Add(Ui.Down(("auto", head.Inset(24, 12, 24, 12)), ("auto", Ui.Rule()), ("auto", problem), ("*", place)));
    }

    private static StackPanel Missing() => Ui.Column(16,
        Ui.Text("This isn’t written yet. Your agent writes it with you: it asks for your resumes and a few answers. Paste this into it:"),
        new Copyable(McpPage.SetUpPrompt, "set-up prompt")).Inset(24).AtMost(800);

    private static string Example(PersonalDocument document) => document switch
    {
        PersonalDocument.Experience => "add my new certificate to my experience",
        PersonalDocument.ApplicationAnswers => "change my form answers: I can start two weeks after an offer",
        _ => "change the jobs I want: no night shifts",
    };
}

/// <summary>A document that an agent wrote in Markdown.</summary>
internal sealed partial class MarkdownView : Grid
{
    public MarkdownView(Items<MarkdownBlock> blocks, string note)
    {
        // Only what is in the window is made, because the experience can be hundreds of lines.
        var parts = new ItemsRepeater
        {
            ItemsSource = blocks.Select<MarkdownBlock, Func<UIElement>>(block => () => View(block)).Prepend(() => Ui.Note(note)).ToList(),
            ItemTemplate = new Maker(), Layout = new StackLayout { Spacing = 12 }, MaxWidth = 1000, Margin = new(24), HorizontalAlignment = HorizontalAlignment.Left,
        };
        Children.Add(Ui.Scrolling(parts));
    }

    /// <summary>Each item makes its own view.</summary>
    private sealed partial class Maker : IElementFactory
    {
        public UIElement GetElement(ElementFactoryGetArgs args) => ((Func<UIElement>)args.Data)();
        public void RecycleElement(ElementFactoryRecycleArgs args) { }
    }

    private static UIElement View(MarkdownBlock block)
    {
        switch (block)
        {
            case MarkdownBlock.Heading { Level: < 3 } heading:
                return Ui.Heading(string.Concat(InlineText.Of(heading.Text).Select(run => run.Text)), heading.Level == 1 ? 24 : 20).Inset(0, heading.Level == 1 ? 8 : 24, 0, 0);
            case MarkdownBlock.Heading heading:
                var small = Rich(heading.Text, size: 14);
                small.FontWeight = FontWeights.Bold;
                return small.Inset(0, 12, 0, 0);
            case MarkdownBlock.Paragraph paragraph:
                return Rich(paragraph.Text);
            case MarkdownBlock.Item item:
                return Ui.Across(10, ("auto", Ui.Text(item.Marker, Look.BrandInk)), ("*", Rich(item.Text))).Inset(item.Depth * 24, 0, 0, 0);
            case MarkdownBlock.Quote quote:
                return new Grid { BorderBrush = Look.Brand, BorderThickness = new(2, 0, 0, 0), Padding = new(12, 0, 0, 0), Children = { Rich(quote.Text, Look.Muted) } };
            case MarkdownBlock.Table table:
                return Table(table);
            case MarkdownBlock.Code code:
                return new Border { Background = Look.RowHover, CornerRadius = new(6), Padding = new(12), Child = Ui.Text(code.Text).Selectable() };
            default:
                return Ui.Rule();
        }
    }

    private static Grid Table(MarkdownBlock.Table table)
    {
        var grid = new Grid { ColumnSpacing = 24, RowSpacing = 8 };
        // Columns with more to say get more room.
        for (var column = 0; column < table.Header.Count; column++)
        {
            var longest = table.Rows.Select(row => row[column].Length).Append(table.Header[column].Length).Max();
            grid.ColumnDefinitions.Add(new() { Width = new(Math.Clamp(longest, 8, 60), GridUnitType.Star) });
        }
        foreach (var (i, row) in table.Rows.Prepend(table.Header).Index())
        {
            grid.RowDefinitions.Add(new() { Height = GridLength.Auto });
            foreach (var (column, text) in row.Index())
            {
                var cell = new Grid { Children = { Rich(text, i == 0 ? Look.MutedSoft : null) } };
                Place(cell, column);
            }
            if (i > 0) continue;
            grid.RowDefinitions.Add(new() { Height = GridLength.Auto });
            var line = Ui.Rule();
            Place(line, 0);
            SetColumnSpan(line, Math.Max(1, table.Header.Count));
        }
        return grid;

        void Place(FrameworkElement part, int column)
        {
            SetColumn(part, column);
            SetRow(part, grid.RowDefinitions.Count - 1);
            grid.Children.Add(part);
        }
    }

    /// <summary>Text with its bold words, links and code. Links between documents lead nowhere here, so they're only text.</summary>
    private static TextBlock Rich(string text, Brush? color = null, double size = 13)
    {
        var block = Ui.Text("", color, size).Selectable();
        block.TextWrapping = TextWrapping.Wrap;
        foreach (var part in InlineText.Of(text))
        {
            var run = new Run { Text = part.Text };
            if (part.IsBold) run.FontWeight = FontWeights.Bold;
            if (part.IsItalic) run.FontStyle = Windows.UI.Text.FontStyle.Italic;
            if (part.Link is not null && Ui.WebLink(part.Link) is { } address)
                block.Inlines.Add(new Hyperlink { NavigateUri = address, Foreground = Look.BrandInk, Inlines = { run } });
            else block.Inlines.Add(run);
        }
        return block;
    }
}

// Import and export

/// <summary>Saves the whole profile as one file, and reads one back.</summary>
internal sealed partial class ProfileTransfer : Grid
{
    public ProfileTransfer(AppModel app)
    {
        var work = new Work(app);
        var done = Ui.Note("").Middle();

        async void Import()
        {
            done.Text = "";
            if (await Files.ToOpen(app, ".json") is not { } path) return;
            if (await work.Run(_ => ProfileFile.Read(File.ReadAllBytes(path))) is not (true, { } file)) return;
            var question = new ProfileDialog(app, file);
            await question.Open();
            if (question.IsDone) done.Text = "Imported";
        }
        async void Export()
        {
            done.Text = "";
            if (await Files.ToSave(app, "cv-scout-profile.json") is not { } path) return;
            if (await work.Run(store => Store.WriteWhole(path, file => file.Write(store.ExportProfile())))) done.Text = "Exported";
        }
        var buttons = Ui.Row(8, Ui.Small("Import", Import), Ui.Small("Export", Export).Tip("Save your experience, form answers and job preferences as one file"), done);
        buttons.Height = 35;
        Children.Add(Ui.Column(8, work.Guard(buttons), work.Problem));
    }
}

internal sealed partial class ProfileDialog : Dialog
{
    public bool IsDone { get; private set; }

    public ProfileDialog(AppModel app, ProfileFile file) : base(app)
    {
        var chosen = file.Parts.ToHashSet();
        Button? import = null;
        import = Ui.Button("Import", async () =>
        {
            IsDone = await Work.Run(store => store.ImportProfile(file, chosen));
            if (IsDone) Hide();
        }, Ui.Kind.Primary);
        var parts = Ui.Column(12);
        foreach (var part in file.Parts)
        {
            var (name, effect) = part switch
            {
                ProfilePart.Experience => ("Experience", "Replaces your experience."),
                ProfilePart.FormAnswers => ("Common answers for forms", "Replaces your form answers. Answers you gave on applications are added to the ones here."),
                _ => ("Job preferences", "Replaces the jobs you want, with the pay, places and other settings on this page. The finder then uses them."),
            };
            parts.Children.Add(Ui.Column(2, Fields.Check(name, true, isOn =>
            {
                if (isOn) chosen.Add(part); else chosen.Remove(part);
                import.IsEnabled = chosen.Count > 0;
            }), Ui.Note(effect).Inset(28, 0, 0, 0)));
        }
        Ask("Import profile",
            Ui.Text($"{(file.ExportedAt is { } exported ? $"Exported on {exported.Day(app.Store.Now)}. " : "")}Choose what to take from it."), parts,
            Ui.Note("Your agent can bring back an earlier version of a document, but not the old settings. Export first if you may want them again."),
            Work.Problem, Work.Guard(Ui.Row(8, import, Ui.Button("Cancel", Hide))));
    }
}
