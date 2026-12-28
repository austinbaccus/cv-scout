namespace CVScout.Desktop;

/// <summary>The accounts that agents made on job sites, and whether they may.</summary>
internal sealed partial class AccountsPage : Grid
{
    private sealed record Everything(bool IsAllowed, Items<SiteAccount> Accounts, Items<Draft> Waiting);

    private readonly AppModel app;
    private readonly Work work;
    private readonly Table<SiteAccount> table;
    private readonly CheckBox allowed;
    private readonly Grid waiting = new();
    private readonly TextBlock empty = Ui.Note("No accounts yet. When an agent makes one to send an application, it shows up here with its password.");

    public AccountsPage(AppModel app)
    {
        (this.app, work) = (app, new(app));
        table = new("Accounts", account => account.Id, account => account.Site, 48) { Menu = Offer };
        allowed = Fields.Check("Let agents make and use accounts on job sites", false, isAllowed => Change(store => store.LetAgentsUseAccounts(isAllowed)));
        var problem = new ProblemBox();
        var rules = Ui.Column(10, allowed, Ui.Note("Agents then sign up with your email address and accept the site’s account terms for you, but only to send an application you approved. They never use accounts from Google, LinkedIn and the like. The browser fills in the passwords, so agents don’t see them. They are in a file in your user folder on this computer."),
            Ui.Banner("Treat every account that CV Scout uses as a throwaway. Don’t keep anything important in one, don’t use its password anywhere else, and never put an account of your own in its place."), waiting);
        Padding = new(24);
        Children.Add(Ui.Down(("auto", Ui.Column(16, problem, work.Problem, Ui.Panel(rules)).Inset(0, 0, 0, 16)), ("*", new Grid { Children = { table, empty } })));
        SizeChanged += (_, size) => table.Use(Columns(size.NewSize.Width - 48));
        _ = new Live<Everything>(this, app, () => db => new(app.Store.AgentsMayUseAccounts(db), app.Store.SiteAccounts(db), app.Store.DraftsForAccounts(db)), Show, problem);
    }

    private void Show(Everything all)
    {
        allowed.IsChecked = all.IsAllowed;
        empty.Show(all.Accounts.Count == 0);
        table.Show(all.Accounts.Count > 0);
        table.Show(all.Accounts);
        waiting.Only(all.Waiting.Count == 0 ? null : Ui.Box(Ui.Across(12,
            ("*", Ui.Text($"{all.Waiting.Count.Of("application")} {(all.Waiting.Count == 1 ? "was" : "were")} left to you because of an account. To try one first, open it under Applications.", size: 12).Middle()),
            ("auto", Ui.Button(all.Waiting.Count == 1 ? "Let agents send it" : $"Let agents send all {all.Waiting.Count.Grouped()}", () =>
            {
                var shown = all.Waiting.Select(draft => new ShownDraft(draft)).ToItems();
                Change(store => store.LetAgentsSignIn(shown));
            }).Tip("You still have to approve them"))), Look.Brand));
    }

    private IEnumerable<Column<SiteAccount>> Columns(double width)
    {
        yield return new("Site", "*", account => ApplicationsPage.CompanyAndTitle(account.Site, $"Made for {account.Company}").Tip(account.Site));
        if (width > 860) yield return new("Signs in as", "*", account => Ui.Line(account.Username ?? account.Email).Tip(account.Username ?? account.Email));
        yield return new("State", "*", account => Ui.Column(1, Ui.Line(account.State.Label, account.State == AccountState.Locked ? Look.BrandInk : null),
            account.Note is { } note ? Ui.Line(note, Look.Muted, 11).Tip(note) : null));
        if (width > 700) yield return new("Last used", "110", account => Ui.Line(account.UsedAt.Ago(app.Store.Now)));
        yield return new("", "210", account => Ui.Row(6, account.State == AccountState.Locked ? Ui.Small("It works again", () => Unlock(account)) : null,
            Ui.Small("Password", () => CopyPassword(account)).Named($"Copy the password for {account.Site}").Tip("Copy the password"))) { IsNumber = true };
    }

    private MenuFlyout Offer(SiteAccount account) => ContextMenu.Of(
        ("It works again", account.State == AccountState.Locked ? () => Unlock(account) : null), ("", null),
        ("Open site", () => Ui.OpenPage($"https://{account.Site}")), ("Copy the name to sign in with", () => Copyable.Copy(account.Username ?? account.Email)), ("Copy password", () => CopyPassword(account)),
        ("", null), ("Forget…", () => Forget(account)));

    private void Unlock(SiteAccount account) => Change(store => store.UnlockAccount(account.Id));

    private async void CopyPassword(SiteAccount account)
    {
        if (await work.Run(store => store.PasswordOf(account.Id)) is (true, { } password)) Copyable.Copy(password, isSecret: true);
    }

    private async void Forget(SiteAccount account)
    {
        var isSure = await Message.Show(app, "Forget this account?",
            $"CV Scout deletes its password, so copy that first if you want to keep it. {account.Site} still has the account, so an agent can’t sign up there with the same address again.",
            "Forget it");
        if (isSure) Change(store => store.ForgetAccount(account.Id));
    }

    private void Change(Action<Store> change) => _ = work.Run(change);
}
