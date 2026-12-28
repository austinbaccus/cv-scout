using System.Globalization;
using CVScout.AgentServer;
using Windows.System;

namespace CVScout.Desktop;

internal sealed partial class SettingsPage : Grid
{
    private readonly AppModel app;
    private readonly Work reading;
    private readonly Grid storage = new();

    public SettingsPage(AppModel app)
    {
        (this.app, reading) = (app, new(app));
        var page = Ui.Column(24, new AllData(app, Read), reading.Problem, storage, new AgentsAndFinder(app), new EmailPanel(app), About()).Inset(24);
        page.MaxWidth = 1440;
        Children.Add(Ui.Scrolling(page));
        Read();
    }

    private async void Read()
    {
        if (await reading.Run(store => store.StorageUse()) is (true, { } use)) storage.Only(new StoragePanel(app, use, Read));
    }

    private Border About() => Ui.Panel(Ui.Column(20, Ui.Heading("About"), Ui.Note($"CV Scout {AppModel.Version}"), Ui.Flow(
        Ui.Button("Check for updates", () => _ = app.Updates.LookNow()),
        Ui.Button("Show data folder", () => _ = Launcher.LaunchFolderPathAsync(app.Folders.Data)),
        Ui.Button("Show log", () => _ = Launcher.LaunchFolderPathAsync(Path.GetDirectoryName(app.Folders.Log))),
        Ui.Button("CV Scout on GitHub", () => Ui.OpenPage("https://github.com/austinbaccus/cv-scout")),
        Ui.Button("Quit", app.Window.Quit))));
}

/// <summary>Who can connect, and how often the finder looks.</summary>
internal sealed partial class AgentsAndFinder : Grid
{
    public AgentsAndFinder(AppModel app)
    {
        var settings = app.Settings;
        var (port, isOpen, names, hours) = (settings.Port.ToString(CultureInfo.InvariantCulture), settings.IsOpenToNetwork, string.Join(", ", settings.AllowedHosts), settings.FinderHours);
        var problem = new ProblemBox();
        var state = Ui.Note("").Middle();
        var extraNames = Fields.Labeled("Extra names this computer is reached under, with commas", names, text => names = text).Wide(460);
        extraNames.Show(isOpen);

        void Save()
        {
            try
            {
                app.Change(old => old.With(port, isOpen, names, hours));
                problem.Show(null);
            }
            catch (Problem mistake)
            {
                problem.Show(mistake.Message);
            }
        }
        void ShowState() => state.Text = app.Steps.Server.Text;
        void Changed() => app.InWindow(ShowState);
        Loaded += (_, _) => { app.Steps.ServerChanged += Changed; ShowState(); };
        Unloaded += (_, _) => app.Steps.ServerChanged -= Changed;

        var open = Fields.Check("Let other computers on your network connect", isOpen, value => { isOpen = value; extraNames.Show(value); });
        Children.Add(Ui.Panel(Ui.Column(20, Ui.Heading("Agents and finder"), open,
            Ui.Note("There is no password, so anyone on your network can then see and change everything here, but only you can approve applications. Windows may ask whether CV Scout can use the network."),
            Ui.Row(16, Fields.Labeled("Port", port, text => port = text).Wide(110), extraNames,
                Fields.Labeled("Read each site again after", new Picker<int>("Read each site again after", hours, AppSettings.Intervals.Select(value => (value, value.Of("hour"))), value => hours = value))),
            problem, Ui.Across(8, ("auto", Ui.Button("Save", Save)), ("*", state)))));
    }
}

/// <summary>Keeps Claude Code from sending email, for as long as the user wants.</summary>
internal sealed partial class EmailPanel : Grid
{
    public EmailPanel(AppModel app)
    {
        var work = new Work(app);
        var place = new Grid();
        var note = Ui.Note("");

        async void Show(bool? turned)
        {
            var (isRead, state) = await work.Run(store =>
            {
                var guard = new EmailGuard(store, AppFolders.Claude);
                if (turned is { } on) guard.Turn(on);
                return (guard.IsPossible, IsOn: guard.IsPossible && guard.IsOn);
            });
            // After a problem, the box goes back to how it was.
            var isOn = isRead ? state.IsOn : turned == false;
            place.Only(Fields.Check("Never let agents send email", isOn, value => Show(value)).Enabled(!isRead || state.IsPossible));
            note.Text = isRead && !state.IsPossible
                ? "Claude Code hasn’t been used on this computer yet."
                : @"Takes away the Gmail tools that send, reply, forward, write drafts, delete or sort email. Agents can still read it. This adds rules to .claude\settings.json in your user folder, so it covers everything you do in Claude Code, also in the Code tab of Claude Desktop. It doesn’t cover Cowork, chats or other harnesses. Turn it off to take the rules out again.";
        }
        Children.Add(Ui.Panel(Ui.Column(20, Ui.Heading("Email"), work.Guard(place), note, work.Problem)));
        Loaded += (_, _) => Show(null);
    }
}

/// <summary>Saves everything as one file, and replaces everything with such a file.</summary>
internal sealed partial class AllData : Grid
{
    public AllData(AppModel app, Action changed)
    {
        var work = new Work(app);
        var done = Ui.Note("").Middle();
        work.Changed += () => { if (work.IsBusy) done.Text = "Working…"; };

        async void Export()
        {
            done.Text = "";
            if (await Files.ToSave(app, "cv-scout.cvscout") is not { } file) return;
            done.Text = await work.Run(store => store.ExportEverything(file)) ? "Exported" : "";
        }
        async void Import()
        {
            done.Text = "";
            // Files from Career Blops end in .blops.
            if (await Files.ToOpen(app, ".cvscout", ".blops") is not { } file) return;
            var (isRead, found) = await work.Run(store => (store.LookInside(file), store.Stats()));
            done.Text = "";
            if (!isRead) return;
            var question = new ImportDialog(app, file, found.Item1, found.Item2);
            await question.Open();
            if (!question.IsDone) return;
            app.Log.Write("Everything was imported from a file");
            done.Text = "Imported";
            changed();
        }
        Children.Add(Ui.Panel(Ui.Column(20, Ui.Heading("All your data"),
            Ui.Note("One file with your jobs, applications, sources, documents, answers, preferences and resumes. Use it to bring everything over from another CV Scout, also from the one for the Mac or the portable version, to move to another computer, or to keep a copy. It has personal details, so keep it to yourself."),
            Ui.Row(8, work.Guard(Ui.Row(8, Ui.Button("Export everything", Export), Ui.Button("Import", Import))), done), work.Problem)));
    }
}

internal sealed partial class ImportDialog : Dialog
{
    public bool IsDone { get; private set; }

    public ImportDialog(AppModel app, string file, DataFileContents inside, Stats here) : base(app)
    {
        static string Summary(int applications, int jobs, int sources) => $"{applications.Of("application")}, {jobs.Of("job")} and {sources.Of("source")}";
        var progress = Ui.Note("");
        async void Load()
        {
            progress.Text = "Importing…";
            IsDone = await Work.Run(store => store.ImportEverything(file));
            progress.Text = "";
            if (IsDone) Hide();
        }
        Ask("Replace everything?",
            Ui.Text($"The file has {Summary(inside.Applications, inside.Jobs, inside.Sources)}, exported on {inside.ExportedAt.ToLocalTime():g}."),
            Ui.Text($"It replaces everything here: {Summary(here.Applications, here.Jobs.Read, here.Sources.Total)}, and your documents, answers and preferences. You can’t undo it, so export first if you want to keep any of that."),
            Ui.Note("Don’t do this while an agent is working. Applications you approved but that weren’t sent have to be approved again."), Work.Problem,
            Ui.Row(8, Work.Guard(Ui.Row(8, Ui.Button("Replace everything", Load, Ui.Kind.Danger), Ui.Button("Cancel", Hide))), progress.Middle()));
    }
}

/// <summary>How much space the files take, and a way to get some back.</summary>
internal sealed partial class StoragePanel : Grid
{
    public StoragePanel(AppModel app, StorageUse use, Action changed)
    {
        var isEmpty = use.OldResumes + use.OldDescriptions == 0;
        var status = Ui.Note(isEmpty ? "There is nothing to clear" : "").Middle();
        var clear = Ui.Button("Clear old files", async () =>
        {
            var question = new ClearDialog(app, use);
            await question.Open();
            if (question.Cleared is not { } cleared) return;
            changed();
            await Message.Show(app, "Cleared", $"{cleared.Resumes.Of("resume")} ({cleared.ResumesBytes.FileSize()}) and {cleared.Descriptions.Of("job description")}.");
        }).Enabled(!isEmpty);
        Children.Add(Ui.Panel(Ui.Column(20, Ui.Heading("Storage"),
            StatsPage.Facts(("Database", use.DatabaseBytes.FileSize()), ("All resumes", use.ResumesBytes.FileSize()),
                ("Old resumes", $"{use.OldResumes.Grouped()} · {use.OldResumesBytes.FileSize()}"),
                ("Old job descriptions", $"{use.OldDescriptions.Grouped()} · {use.OldDescriptionsBytes.FileSize()}")),
            Ui.Note($"Old resumes are those a newer version replaced. Resumes and descriptions of jobs you didn’t apply to are old {Store.KeepDays} days after the posting closed, or after a job you rejected was last seen."),
            Ui.Row(8, clear, status))));
    }
}

internal sealed partial class ClearDialog : Dialog
{
    public Cleared? Cleared { get; private set; }

    public ClearDialog(AppModel app, StorageUse use) : base(app)
    {
        async void Clear()
        {
            if (await Work.Run(store => store.ClearOldFiles()) is not (true, { } cleared)) return;
            Cleared = cleared;
            Hide();
        }
        Ask("Clear old files?",
            Ui.Text($"This deletes {use.OldResumes.Of("old resume")} and {use.OldDescriptions.Of("old job description")}. You can’t undo it."),
            Ui.Note("Your applications, the resumes sent with them, your documents and your saved answers stay."), Work.Problem,
            Work.Guard(Ui.Row(8, Ui.Button("Clear old files", Clear, Ui.Kind.Danger), Ui.Button("Keep them", Hide))));
    }
}
