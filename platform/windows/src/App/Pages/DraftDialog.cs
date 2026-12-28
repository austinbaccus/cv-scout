namespace CVScout.Desktop;

/// <summary>
/// One prepared application: what will be sent, what is missing, and what the user can do about it.
///
/// It stays as it was when it opened, until the user changes it here. So an approval is always for what is on the screen: if an agent
/// changed it in the meantime, the store refuses.
/// </summary>
internal sealed partial class DraftDialog : Dialog
{
    private readonly Dictionary<string, string> answers = [];
    private readonly Grid layout = new();
    private Draft draft;
    private bool isEditing;

    public DraftDialog(AppModel app, Draft draft) : base(app)
    {
        this.draft = draft;
        this.Named($"Application at {draft.Company}");
        layout.Width = 720;
        Content = layout;
        Show();
    }

    private void Show()
    {
        (Work.Problem.Parent as Panel)?.Children.Remove(Work.Problem);
        var head = Ui.Column(14, Ui.Heading(draft.Company), Ui.Text(draft.Title),
            Ui.Row(16, draft.Progress is { } progress ? Marks.Progress(progress, draft.Attention) : null, JobView.Facts(draft.Place, draft.Pay)),
            Ui.Row(8, draft.Resume is { } file ? JobView.OpenResume(App, "Open resume", file) : null, Ui.Outside("Open form", draft.FormUrl),
                Ui.Outside("View posting", draft.Url)));
        var body = Ui.Scrolling(Body().Inset(24));
        // As high as the window allows, and at least a few answers.
        body.MaxHeight = Math.Clamp(((FrameworkElement)App.Window.Content).ActualHeight - 360, 120, 520);
        layout.Only(Ui.Down(("auto", head.Inset(24)), ("auto", Ui.Rule()), ("auto", body), ("auto", Ui.Rule()),
            ("auto", Ui.Column(12, Work.Problem, Work.Guard(Buttons())).Inset(24, 16, 24, 16))));
    }

    private StackPanel Body()
    {
        var body = Ui.Column(18,
            draft.Progress == JobProgress.CheckSent
                ? Ui.Banner("An agent may have sent this, but saw no confirmation. Look for a confirmation email first, then say what happened.") : null,
            draft.Blocker is { } blocker
                ? Ui.Banner(blocker + (Store.NeedsOnlyAnAccount(draft)
                    ? " If you allowed it under Accounts, an agent can make the account and sign in. You still approve the application first. Or send it yourself, and press “I applied”."
                    : " You have to send this one yourself: open the form, copy the answers below, and press “I applied”.")) : null,
            draft.Note is { } note && note != draft.Blocker ? Ui.Note(note) : null);
        if (draft.IsEditable)
        {
            foreach (var item in draft.Missing) body.Children.Add(Question(item));
        }
        foreach (var item in draft.Answers)
        {
            body.Children.Add(Ui.Column(6, Ui.Note(item.Question + (item.Source == AnswerSource.Written ? " · Written by the agent" : "")),
                isEditing && draft.IsEditable
                    ? Fields.Box(item.Question, answers.GetValueOrDefault(item.Question, item.Answer), text => answers[item.Question] = text)
                    : new Copyable(item.Answer, $"the answer to {item.Question}")));
        }
        return body;
    }

    private StackPanel Question(MissingAnswer item)
    {
        var given = answers.GetValueOrDefault(item.Question, "");
        return Ui.Column(6, Ui.Text(item.Question + (item.Required ? "" : " (optional)")),
            item.Options.Count == 0
                ? Fields.Box(item.Question, given, text => answers[item.Question] = text)
                : new Picker<string>(item.Question, given, [("", "Choose"), .. item.Options.Distinct().Select(option => (option, option))], text => answers[item.Question] = text),
            item.Why is { } why ? Ui.Note(why) : null);
    }

    private FlowPanel Buttons()
    {
        var job = draft.JobId;
        var buttons = Ui.Flow(Ui.Button("Close", Hide));
        void Add(string name, Action action, Ui.Kind kind = Ui.Kind.Secondary, string? help = null) => buttons.Children.Add(Ui.Button(name, action, kind).Tip(help));

        if (draft.IsEditable)
        {
            if (isEditing || draft.Missing.Count > 0) Add("Save answers", Save, Ui.Kind.Primary);
            if (isEditing) Add("Cancel", () => { isEditing = false; answers.Clear(); Show(); });
            else if (draft.Answers.Count > 0) Add("Edit answers", () => { isEditing = true; Show(); });
            Add("Prepare again", () => Finish(store => store.DiscardDraft(job)), help: "An agent reads the form and fills it in from scratch");
            Add("Not interested", () => Finish(store => store.Judge(job, false, Decider.User)));
        }
        switch (draft.Progress)
        {
            case JobProgress.NeedsYou:
                if (Store.NeedsOnlyAnAccount(draft))
                {
                    var shown = new ShownDraft(draft);
                    Add("Let an agent sign in", () => Stay(store => { store.LetAgentsSignIn([shown]); return store.Draft(job); }),
                        help: "An agent makes the account when it sends this, or uses the one it has");
                }
                Add("I applied", () => Finish(store => store.AddApplication(job)), draft.Blocker is null ? Ui.Kind.Secondary : Ui.Kind.Primary);
                break;
            case JobProgress.ToApprove when !isEditing:
                Add("Approve", () => { var shown = new ShownDraft(draft); Finish(store => store.Approve([shown])); }, Ui.Kind.Primary);
                break;
            case JobProgress.Approved:
                Add("Don’t send it yet", () => Stay(store => store.TakeBackApproval(job)));
                break;
            case JobProgress.CheckSent:
                Add("It wasn’t sent", () => Stay(store => { store.SettleSubmission(job, sent: false); return store.Draft(job); }));
                Add("It was sent", () => Finish(store => store.SettleSubmission(job, sent: true)), Ui.Kind.Primary);
                break;
        }
        return buttons;
    }

    private void Save()
    {
        // Questions that were left empty are handed in too: optional ones are then skipped.
        var given = new Dictionary<string, string>(answers);
        foreach (var item in draft.Missing) given.TryAdd(item.Question, "");
        var shown = new ShownDraft(draft);
        Stay(store => store.AnswerDraft(shown, given));
    }

    /// <summary>Does something, and shows how the application is then.</summary>
    private async void Stay(Func<Store, Draft> change)
    {
        if (await Work.Run(change) is not (true, { } changed)) return;
        (draft, isEditing) = (changed, false);
        answers.Clear();
        Show();
    }
}
