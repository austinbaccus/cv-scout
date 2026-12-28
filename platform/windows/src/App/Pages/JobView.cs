namespace CVScout.Desktop;

/// <summary>One job with its description, and what can be done about it.</summary>
internal sealed partial class JobView : Grid
{
    private sealed record Shown(Job Job, Resume? Resume);

    private readonly AppModel app;
    private readonly long id;
    private readonly Action leaves;
    private readonly Work work;
    private readonly StackPanel parts = Ui.Column(24);
    private Shown? shown;

    /// <summary>The user probably filled in the form, so "I applied" stands out.</summary>
    private bool hasOpenedForm;
    private bool isAsking;
    private string feedback = "";

    /// <summary>With little room, the names of the steps go above them.</summary>
    public bool IsNarrow { get; set { if (field != value) { field = value; Show(); } } }

    /// <param name="leaves">Called right before a decision that takes the job off the list.</param>
    public JobView(AppModel app, long id, Action leaves)
    {
        (this.app, this.id, this.leaves, work) = (app, id, leaves, new(app));
        var problem = new ProblemBox();
        Children.Add(Ui.Scrolling(Ui.Column(24, problem, parts).Inset(24)));
        _ = new Live<Shown>(this, app, () => db => new(app.Store.Job(db, id), app.Store.ResumeFor(db, id)), found => { shown = found; Show(); }, problem);
    }

    private void Show()
    {
        if (shown is not { } it) return;
        // It's still in the old parts, and can only be in one place.
        (work.Problem.Parent as Panel)?.Children.Remove(work.Problem);
        parts.Children.Clear();
        foreach (var part in Parts(it.Job, it.Resume))
        {
            if (part is not null) parts.Children.Add(part);
        }
    }

    private IEnumerable<UIElement?> Parts(Job job, Resume? resume)
    {
        yield return Ui.Column(14, Ui.Label(job.Company), Ui.Heading(job.Title, 24),
            Facts(job.Place, job.Pay ?? "Pay not stated", job.PostedAt is { } posted ? $"Posted {posted.Day(app.Store.Now)}" : null,
                job.SourceName is { } source ? $"From {source}" : null),
            work.Guard(Buttons(job)));
        yield return work.Problem;
        if (job.ClosedAt is { } closed) yield return Ui.Banner($"This posting was taken down {closed.Ago(app.Store.Now)}.");
        if (job.DecidedBy is { } decider)
        {
            var by = decider switch { Decider.Filter => "Rejected by the filter", Decider.Agent => "Reviewed by an agent", _ => "Decided by you" };
            yield return Ui.Note(by + (job.Rank is { } rank ? $", rank {rank}" : "") + (job.Reason is { } reason ? $": {reason}" : "")).Selectable();
        }
        yield return work.Guard(Steps(job, resume));
        yield return Ui.Rule();
        yield return Ui.Text(job.Description ?? (job.DecidedBy == Decider.Filter
            ? "The description isn’t kept for jobs the filter rejects. View the posting to read it."
            : "No description was saved. View the posting to read it.")).Selectable().AtMost(900);
    }

    /// <summary>Short facts next to each other.</summary>
    public static TextBlock Facts(params ReadOnlySpan<string?> facts)
    {
        var there = new List<string>();
        foreach (var fact in facts) if (fact is not null) there.Add(fact);
        return Ui.Note(string.Join("   ", there)).Selectable();
    }

    private FlowPanel Buttons(Job job)
    {
        Button? applied = null;
        var open = Ui.Button("Open application", () =>
        {
            Ui.OpenPage(job.ApplyUrl ?? job.Url);
            hasOpenedForm = true;
            if (applied is not null) Ui.Paint(applied, Ui.Kind.Primary);
        }, Ui.Kind.Primary);
        var buttons = Ui.Flow(open);
        if (job.ApplicationId is not null)
        {
            var done = Ui.Label("Applied");
            done.Height = 35;
            done.Padding = new(4, 9, 4, 0);
            buttons.Children.Add(done);
        }
        else
        {
            applied = Ui.Button("I applied", () => Act(store => store.AddApplication(id)), hasOpenedForm ? Ui.Kind.Primary : Ui.Kind.Secondary);
            buttons.Children.Add(applied);
            if (job.Status != JobStatus.Accepted) buttons.Children.Add(Ui.Button("Interested", () => Act(store => store.Judge(id, true, Decider.User))));
            if (job.Status != JobStatus.Rejected) buttons.Children.Add(Ui.Button("Not interested", () => Act(store => store.Judge(id, false, Decider.User))));
        }
        if (job.ApplyUrl is { } form && form != job.Url) buttons.Children.Add(Ui.Outside("View posting", job.Url, (name, action) => Ui.Button(name, action)));
        return buttons;
    }

    private void Act(Action<Store> change)
    {
        leaves();
        _ = work.Run(change);
    }

    // The job's fit and, once the user is interested, how far its resume and application are

    private StackPanel Steps(Job job, Resume? resume)
    {
        Items<int> fits = job.Fit == 0 ? [0, 5, 4, 3, 2, 1] : [5, 4, 3, 2, 1];
        var fit = new Picker<int>("Fit", job.Fit, fits.Select(value => (value, Wording.Fits[value])), value =>
        {
            if (value != 0) _ = work.Run(store => { store.Rate(id, value, Decider.User); });
        });
        var reason = job.FitBy == Decider.User ? "Rated by you" : job.FitReason;
        var steps = Ui.Column(12, Step("Fit", Ui.Row(8, fit, IsNarrow ? null : Marks.Fit(job.Fit)), reason is null ? null : Ui.Note(reason)));
        if (job.Status != JobStatus.Accepted || job.ApplicationId is not null) return steps;

        steps.Children.Add(Step("Resume", ResumeState(resume), isAsking ? Request() : null));
        steps.Children.Add(Step("Application",
            job.Progress is JobProgress.NeedsYou or JobProgress.ToApprove or JobProgress.Approved or JobProgress.Sending or JobProgress.CheckSent
                ? Ui.Row(12, Marks.Progress(job.Progress.Value), Ui.Small("Look at it", LookAtIt)) : Ui.Note("Not started")));
        return steps;
    }

    private FrameworkElement Step(string name, params ReadOnlySpan<UIElement?> parts)
    {
        var title = Ui.Text(name, Look.MutedSoft, 12);
        var content = Ui.Column(8, parts);
        if (IsNarrow) return Ui.Column(6, title, content);
        title.Margin = new(0, 4, 0, 0);
        return Ui.Across(24, ("90", title), ("*", content));
    }

    private FrameworkElement ResumeState(Resume? resume) => resume?.State switch
    {
        Core.ResumeState.Ready => Ui.Row(8, resume.File is { } file ? OpenResume(app, "Open resume", file) : null,
            isAsking ? null : Ui.Small("Ask for changes", () => { isAsking = true; Show(); })),
        Core.ResumeState.Waiting => Ui.Note("Being checked and laid out"),
        Core.ResumeState.Failed => Ui.Note($"An agent will try again. {string.Join(". ", resume.Problems)}"),
        Core.ResumeState.SentBack => Ui.Note($"An agent will change it. You asked: {resume.Feedback}"),
        _ => Ui.Note("Not made yet"),
    };

    private StackPanel Request()
    {
        Button? send = null;
        send = Ui.Small("Send back", async () =>
        {
            if (!await work.Run(store => { store.SendBackResume(id, feedback); })) return;
            (isAsking, feedback) = (false, "");
            Show();
        }).Enabled(feedback != "");
        var box = Fields.Box("What should change", feedback, text => { feedback = text; send.IsEnabled = text != ""; }, lines: 3);
        return Ui.Column(8, Ui.Note("What should change?"), box, Ui.Row(8, send, Ui.Small("Cancel", () => { isAsking = false; Show(); }))).AtMost(520);
    }

    private async void LookAtIt()
    {
        if (await work.Run(store => store.Draft(id)) is (true, { } draft)) await new DraftDialog(app, draft).Open();
    }

    /// <summary>Opens a resume in the user's PDF app.</summary>
    public static Button OpenResume(AppModel app, string name, string file, Func<string, Action, Button>? make = null) => (make ?? Ui.Small)(name, async () =>
    {
        try
        {
            await Windows.System.Launcher.LaunchFileAsync(await Windows.Storage.StorageFile.GetFileFromPathAsync(app.Store.ResumeFile(file)));
        }
        catch (Exception error)
        {
            app.Log.Write("A resume can't be opened", error);
            await Message.Show(app, "Can’t open this resume", "The file may have been deleted or moved.");
        }
    });
}
