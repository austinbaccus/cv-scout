using System.Text.RegularExpressions;

namespace CVScout.Core;

/// <summary>How far an account on a job site is.</summary>
public enum AccountState
{
    /// <summary>An agent was given it to sign up with, and hasn't said yet what came of it.</summary>
    New,
    /// <summary>The site sent an email with a link to confirm the address.</summary>
    Waiting,
    Working,
    /// <summary>Agents leave it alone until the user has looked at it.</summary>
    Locked,
}

/// <summary>The user's account with one employer, which an agent made. Its password isn't here, only which one it is.</summary>
/// <param name="Site">The host that the account is for, such as acme.wd5.myworkdayjobs.com.</param>
/// <param name="PasswordName">What agents type instead of the password.</param>
public sealed record SiteAccount(
    long Id, string Site, string Company, string Email, AccountState State, string PasswordName, string? Note, DateTimeOffset CreatedAt, DateTimeOffset UsedAt)
{
    internal static SiteAccount From(Row row) => new(
        row.Id("id"), row.Text("site"), row.Text("company"), row.Text("email"), row.Choice<AccountState>("state"), row.Text("password_name"),
        row.TextOrNull("note"), row.Time("created_at"), row.Time("used_at"));
}

/// <summary>An account for an agent to use now.</summary>
/// <param name="Password">What to type instead of the password.</param>
/// <param name="ConfirmationLinks">A link to confirm the address has to start with one of these.</param>
public sealed record AccountToUse(string Site, string Email, AccountState State, string Password, string? Note, Items<string> ConfirmationLinks);

/// <summary>The sites where agents can have accounts. Only Workday so far, where each employer has accounts of its own.</summary>
public static class AccountSite
{
    /// <summary>What the addresses of their forms end with.</summary>
    public static readonly Items<string> Domains = ["myworkdayjobs.com", "myworkdaysite.com"];

    private static readonly Regex own = Pattern.Loose(@"\Ahttps://([a-z0-9_\-]+\.wd[0-9]+\.myworkdayjobs\.com)(?:[/?#].*)?\z");
    private static readonly Regex common = Pattern.Loose(@"\Ahttps://(wd[0-9]+)\.myworkdaysite\.com(?:/[a-z]{2}-[a-z]{2})?/recruiting/([a-z0-9_\-]+)(?:[/?#].*)?\z");

    /// <summary>The site whose account a form needs, or null if agents can't have one there.</summary>
    public static string? Of(string url)
    {
        if (own.Match(url) is { Success: true } host) return host.Groups[1].Value.ToLowerInvariant();
        return common.Match(url) is { Success: true } path ? $"{path.Groups[2].Value}.{path.Groups[1].Value}.myworkdayjobs.com".ToLowerInvariant() : null;
    }

    /// <summary>What a link in the site's email has to start with.</summary>
    internal static Items<string> Links(string site) => [$"https://{site}/", $"https://{site.Split('.')[1]}.myworkdaysite.com/"];
}

public sealed partial class Store
{
    private SitePasswords Passwords => new(Folders.Passwords);

    // For the user

    /// <summary>Whether agents may make accounts, accept a site's terms for them, and sign in. Only the user can change it.</summary>
    public bool AgentsMayUseAccounts() => Database.Read(AgentsMayUseAccounts);

    public bool AgentsMayUseAccounts(Db db) => db.IsTrue("SELECT allowed FROM site_account_rules");

    public void LetAgentsUseAccounts(bool allowed) => Database.Write(db =>
    {
        if (allowed) FillPasswords(db);
        db.Run("UPDATE site_account_rules SET allowed = $allowed", ("allowed", allowed));
    });

    public Items<SiteAccount> SiteAccounts() => Database.Read(SiteAccounts);

    public Items<SiteAccount> SiteAccounts(Db db) => db.All("SELECT * FROM site_accounts ORDER BY company COLLATE NOCASE, site", Core.SiteAccount.From);

    private static SiteAccount SiteAccount(Db db, long id) =>
        db.First("SELECT * FROM site_accounts WHERE id = $id", Core.SiteAccount.From, ("id", id)) ?? throw new Problem("There is no such account any more");

    private static SiteAccount? AccountOn(Db db, string site) => db.First("SELECT * FROM site_accounts WHERE site = $site", Core.SiteAccount.From, ("site", site));

    /// <summary>For the user only. No tool gives it to an agent.</summary>
    public string PasswordOf(long account)
    {
        var name = Database.Read(db => SiteAccount(db, account)).PasswordName;
        return Passwords.All().FirstOrDefault(item => item.Name == name).Password ?? throw new Problem("The password of this account isn't on this computer any more");
    }

    /// <summary>The user looked at a locked account, so agents can sign in again.</summary>
    public void UnlockAccount(long account) => Database.Write(db =>
    {
        db.Run("UPDATE site_accounts SET state = 'working', note = NULL WHERE id = $id AND state = 'locked'", ("id", account));
    });

    /// <summary>Forget an account and its password. The site still has it.</summary>
    public void ForgetAccount(long account) => Database.Write(db =>
    {
        var name = SiteAccount(db, account).PasswordName;
        db.Run("DELETE FROM site_accounts WHERE id = $id", ("id", account));
        Passwords.Remove(name);
    });

    private static Items<string> UsedPasswords(Db db) => db.All("SELECT password_name FROM site_accounts", row => row.Text("password_name"));

    private void FillPasswords(Db db) => Passwords.Fill(UsedPasswords(db));

    /// <summary>Whether the first thing in an agent's way is an account that it can have. Another blocker may still come after that.</summary>
    public static bool NeedsOnlyAnAccount(Draft draft) =>
        draft is { State: Core.DraftState.NeedsUser, BlockerKind: Attention.AccountNeeded } && AccountSite.Of(draft.FormUrl) is not null;

    private static bool IsLocked(Db db, Draft draft) => AccountSite.Of(draft.FormUrl) is { } site && AccountOn(db, site)?.State == AccountState.Locked;

    /// <summary>Applications that were left to the user because the site wants an account, which agents can have there now.</summary>
    public Items<Draft> DraftsForAccounts(Db db) => AgentsMayUseAccounts(db) ? Drafts(db).Where(draft => NeedsOnlyAnAccount(draft) && !IsLocked(db, draft)).ToItems() : [];

    /// <summary>The user lets agents send these after all. They still have to be approved.</summary>
    public void LetAgentsSignIn(IReadOnlyCollection<ShownDraft> batch) => Database.Write(db =>
    {
        if (!AgentsMayUseAccounts(db)) throw new Problem("Agents aren't allowed to use accounts");
        foreach (var item in batch)
        {
            var draft = Shown(db, item, Core.DraftState.NeedsUser);
            if (!NeedsOnlyAnAccount(draft)) throw new Problem($"The application to {draft.Company} has changed. Look at it again first");
            if (IsLocked(db, draft)) throw new Problem($"The account at {draft.Company} needs you first. Look at it under Accounts");
            db.Run("UPDATE drafts SET blocker = NULL, blocker_kind = NULL, note = NULL, state = $state, version = version + 1, updated_at = $now WHERE job_id = $job",
                ("state", DraftState(draft.Missing, null)), ("now", Now), ("job", item.Job));
        }
    });

    // For agents

    /// <summary>The account for an application that is being sent. The first time there, that's a new one to sign up with.</summary>
    public AccountToUse AccountToUse(long job) => Database.Write(db =>
    {
        if (!AgentsMayUseAccounts(db))
            throw new Problem("The user hasn't allowed agents to use accounts. Don't sign in or make one: this application is blocked");
        var draft = Draft(db, job);
        if (draft.State != Core.DraftState.Sending)
            throw new Problem("Only an application that's being sent can get an account. Call start_submission first");
        var site = AccountSite.Of(draft.FormUrl)
            ?? throw new Problem("Agents can't have an account on this site. Don't sign in or make one: this application is blocked");
        if (AccountOn(db, site) is null) AddAccount(db, site, draft.Company);
        db.Run("UPDATE site_accounts SET used_at = $now WHERE site = $site", ("now", Now), ("site", site));
        var account = AccountOn(db, site)!;
        if (account.State == AccountState.Locked)
            throw new Problem($"The user has to look at this account first. Don't sign in: this application is blocked. {account.Note}".Trim());
        if (Passwords.All().All(item => item.Name != account.PasswordName))
            throw new Problem("The password of this account isn't on this computer. Don't sign in: this application is blocked");
        return new AccountToUse(site, account.Email, account.State, account.PasswordName, account.Note, AccountSite.Links(site));
    });

    private void AddAccount(Db db, string site, string company)
    {
        var email = ExperienceLayout.Contact(Document(db, PersonalDocument.Experience)).GetValueOrDefault("Email")
            ?? throw new Problem("The experience document has no email address to sign up with");
        FillPasswords(db);
        var used = UsedPasswords(db);
        // The oldest, because the agent's browser may have started a while ago.
        var password = Passwords.All().First(item => !used.Contains(item.Name)).Name;
        db.Run("INSERT INTO site_accounts (site, company, email, password_name, created_at, used_at) VALUES ($site, $company, $email, $password, $now, $now)",
            ("site", site), ("company", company), ("email", email), ("password", password), ("now", Now));
        FillPasswords(db);
    }

    /// <summary>What came of signing up or in, for the site of an application's form.</summary>
    public SiteAccount SaveAccount(long job, AccountState state, string? note = null) => Database.Write(db =>
    {
        var account = AccountSite.Of(Draft(db, job).FormUrl) is { } site ? AccountOn(db, site) : null;
        if (account is null) throw new Problem("There is no account for this site. Call get_site_account first");
        if (state == AccountState.New) throw new Problem("Say what came of it: waiting, working or locked");
        if (account.State == AccountState.Locked && state != AccountState.Locked)
            throw new Problem("Only the user can unlock this account, in CV Scout under Accounts");
        if (state == AccountState.Locked && note?.OrNull() is null) throw new Problem("Say in `note` what the site showed, so the user knows what to do");
        db.Run("UPDATE site_accounts SET state = $state, note = $note WHERE id = $id", ("state", state.Name()), ("note", note?.OrNull()), ("id", account.Id));
        return SiteAccount(db, account.Id);
    });
}
