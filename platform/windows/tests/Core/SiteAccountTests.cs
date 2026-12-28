using static CVScout.Tests.Installation;

namespace CVScout.Tests.Core;

public sealed class SiteAccountTests : IDisposable
{
    private readonly Installation app = new();
    private Store Store => app.Store;
    private const string Form = "https://acme.wd5.myworkdayjobs.com/Careers/job/1";

    public void Dispose() => app.Dispose();

    /// <summary>An application that is being sent, to a form at this address.</summary>
    private async Task<long> Sending(int n, string url = Form)
    {
        var job = app.Accepted(n);
        app.MakeResume(job);
        Store.Approve([new(await Store.SaveDraft(job, url, [Answer]))]);
        Store.StartSubmission(job);
        return job;
    }

    private string[] Names() => [.. new SitePasswords(Store.Folders.Passwords).All().Select(item => item.Name)];

    [Fact]
    public async Task NothingHappensUnlessTheUserAllowsIt()
    {
        var job = await Sending(1);
        Assert.False(Store.AgentsMayUseAccounts());
        Expect.Refused("hasn't allowed", () => Store.AccountToUse(job));
        Store.LetAgentsUseAccounts(true);
        Store.AccountToUse(job);
        Store.LetAgentsUseAccounts(false);
        Expect.Refused("hasn't allowed", () => Store.AccountToUse(job));
        Assert.Single(Store.SiteAccounts());
    }

    [Fact]
    public async Task OnlyAnApprovedApplicationOnASupportedSiteGetsOne()
    {
        Store.LetAgentsUseAccounts(true);
        var job = app.Accepted();
        app.MakeResume(job);
        var draft = await Store.SaveDraft(job, Form, [Answer]);
        Expect.Refused("being sent", () => Store.AccountToUse(job));
        Store.Approve([new(draft)]);
        Expect.Refused("being sent", () => Store.AccountToUse(job));
        var other = await Sending(2, "https://www.linkedin.com/jobs/1");
        Expect.Refused("on this site", () => Store.AccountToUse(other));
        Assert.Empty(Store.SiteAccounts());
    }

    [Fact]
    public async Task ApplicationsToOneEmployerShareAnAccount()
    {
        Store.LetAgentsUseAccounts(true);
        var (first, second) = (await Sending(1), await Sending(2, "https://wd5.myworkdaysite.com/recruiting/acme/x"));
        var third = await Sending(3, "https://other.wd5.myworkdayjobs.com/x");
        var made = Store.AccountToUse(first);
        Assert.Equal((AccountState.New, "sam@example.com", "acme.wd5.myworkdayjobs.com"), (made.State, made.Email, made.Site));
        Assert.Equal(["https://acme.wd5.myworkdayjobs.com/", "https://wd5.myworkdaysite.com/"], made.ConfirmationLinks);
        Store.SaveAccount(first, AccountState.Working);
        var again = Store.AccountToUse(second);
        Assert.Equal((AccountState.Working, made.Password), (again.State, again.Password));
        Assert.NotEqual(made.Password, Store.AccountToUse(third).Password);
        Assert.Equal(2, Store.SiteAccounts().Select(account => Store.PasswordOf(account.Id)).Distinct().Count());
    }

    [Fact]
    public async Task AnAccountCanBeElsewhereThanTheForm()
    {
        Store.LetAgentsUseAccounts(true);
        var (first, second) = (await Sending(1, "https://careers.acme.com/1"), await Sending(2, "https://careers.acme.com/2"));
        var other = await Sending(3, "https://jobs.globex.com/1");
        Expect.Refused("on this site", () => Store.AccountToUse(first, "https://accounts.google.com/signin"));
        var made = Store.AccountToUse(first, "https://login.example.com/acme");
        Assert.Equal("login.example.com", made.Site);
        Assert.Equal(["https://login.example.com/", "https://www.login.example.com/", "https://careers.acme.com/", "https://www.careers.acme.com/"], made.ConfirmationLinks);
        Store.SaveAccount(first, AccountState.Working, username: "samdoe");
        Store.SaveAccount(first, AccountState.Working);
        // The next form there needs no address for it, and another employer can share it.
        var again = Store.AccountToUse(second);
        Assert.Equal((made.Password, "samdoe", AccountState.Working), (again.Password, again.Username, again.State));
        Assert.Equal(made.Password, Store.AccountToUse(other, "https://login.example.com/globex").Password);
        Store.ForgetAccount(Store.SiteAccounts()[0].Id);
        Assert.Equal("careers.acme.com", Store.AccountToUse(second).Site);
    }

    [Fact]
    public async Task ALockedAccountWaitsForTheUser()
    {
        Store.LetAgentsUseAccounts(true);
        var job = await Sending(1);
        Expect.Refused("get_site_account", () => Store.SaveAccount(job, AccountState.Working));
        Store.AccountToUse(job);
        Expect.Refused("note", () => Store.SaveAccount(job, AccountState.Locked));
        Expect.Refused("what came of it", () => Store.SaveAccount(job, AccountState.New));
        Store.SaveAccount(job, AccountState.Locked, "The address already has an account");
        Expect.Refused("already has an account", () => Store.AccountToUse(job));
        Expect.Refused("Only the user", () => Store.SaveAccount(job, AccountState.Working));
        Store.UnlockAccount(Store.SiteAccounts()[0].Id);
        Assert.Equal(AccountState.Working, Store.AccountToUse(job).State);
    }

    [Fact]
    public async Task PasswordsAreMadeAheadAndNeverUsedTwice()
    {
        // The browser reads the file when it starts, so an account has to get a password that was there before.
        var before = Names();
        Assert.Equal((SitePasswords.Spare, SitePasswords.Spare), (before.Length, before.Distinct().Count()));
        Store.LetAgentsUseAccounts(true);
        var job = await Sending(1);
        var name = Store.AccountToUse(job).Password;
        Assert.Equal(before[0], name);
        Assert.Equal(SitePasswords.Spare + 1, Names().Length);
        Assert.Equal(before, Names().Take(before.Length));

        Store.ForgetAccount(Store.SiteAccounts()[0].Id);
        Assert.DoesNotContain(name, Names());
        Assert.Equal(before[1], Store.AccountToUse(job).Password);
    }

    [Fact]
    public void PasswordsSuitSitesAndStayPrivate()
    {
        var all = new SitePasswords(Store.Folders.Passwords).All();
        Assert.All(all, item =>
        {
            Assert.Matches("^CV_SCOUT_PASSWORD_[a-z0-9]{10}$", item.Name);
            Assert.Matches(@"^[A-Za-z0-9!@*_\-]{20}$", item.Password);
            foreach (var kind in new[] { "[a-z]", "[A-Z]", "[0-9]", @"[!@*_\-]" }) Assert.Matches(kind, item.Password);
        });
        Assert.Equal(all.Count, all.Select(item => item.Password).Distinct().Count());
        if (!OperatingSystem.IsWindows()) Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(Store.Folders.Passwords));
    }

    [Fact]
    public async Task ALostPasswordIsNoticed()
    {
        Store.LetAgentsUseAccounts(true);
        var job = await Sending(1);
        Store.AccountToUse(job);
        File.Delete(Store.Folders.Passwords);
        Expect.Refused("isn't on this computer", () => Store.AccountToUse(job));
        Expect.Refused("isn't on this computer", () => Store.PasswordOf(Store.SiteAccounts()[0].Id));
    }

    [Fact]
    public async Task TheExportHasNoAccountsAndAnImportKeepsThem()
    {
        Store.LetAgentsUseAccounts(true);
        Store.AccountToUse(await Sending(1));
        var file = Path.Combine(app.Folder, "all.cvscout");
        Store.ExportEverything(file);
        Store.ImportEverything(file);
        Assert.Single(Store.SiteAccounts());
        Assert.True(Store.AgentsMayUseAccounts());

        using var other = new Installation(isSetUp: false);
        other.Store.ImportEverything(file);
        Assert.Empty(other.Store.SiteAccounts());
        Assert.False(other.Store.AgentsMayUseAccounts());
    }

    [Fact]
    public async Task ApplicationsThatOnlyNeedAnAccountCanGoToAgents()
    {
        async Task<long> Blocked(int n, string blocker, string url = Form, params MissingAnswer[] missing)
        {
            var job = app.Accepted(n);
            app.MakeResume(job);
            await Store.SaveDraft(job, url, [Answer], missing, blocker);
            return job;
        }
        var ready = await Blocked(1, "Workday needs an account before the form shows.");
        var asks = await Blocked(2, "You have to sign in first.", Form, Notice);
        var captcha = await Blocked(3, "Signing up has a CAPTCHA.");
        await Blocked(4, "It needs an account.", "https://www.linkedin.com/jobs");
        Items<Draft> Found() => Store.Database.Read(Store.DraftsForAccounts);
        Assert.Empty(Found());
        Expect.Refused("allowed", () => Store.LetAgentsSignIn([new(Store.Draft(ready))]));

        Store.LetAgentsUseAccounts(true);
        Assert.Equal([ready, asks], Found().Select(draft => draft.JobId).Order());
        Store.Database.Write(db => db.Run("""
            INSERT INTO site_accounts (site, company, email, password_name, state, created_at, used_at)
              VALUES ('acme.wd5.myworkdayjobs.com', 'Acme', 'sam@example.com', 'CV_SCOUT_PASSWORD_x', 'locked', 0, 0)
            """));
        Assert.Empty(Found());
        Expect.Refused("needs you first", () => Store.LetAgentsSignIn([new(Store.Draft(ready))]));
        Store.UnlockAccount(Store.SiteAccounts()[0].Id);
        ShownDraft[] shown = [.. Found().Select(draft => new ShownDraft(draft))];
        Store.LetAgentsSignIn(shown);
        Assert.Equal((JobProgress.ToApprove, JobProgress.NeedsYou, JobProgress.NeedsYou), (app.Progress(ready), app.Progress(asks), app.Progress(captcha)));
        Assert.Equal((null, null), (Store.Draft(asks).Blocker, Store.Draft(asks).BlockerKind));
        Assert.Empty(Found());
        Expect.Refused("has changed", () => Store.LetAgentsSignIn(shown));
    }
}
