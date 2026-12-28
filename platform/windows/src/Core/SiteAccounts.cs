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

/// <summary>The user's account on one job site, which an agent made. Its password isn't here, only which one it is.</summary>
/// <param name="Site">Where one signs in, such as careers.acme.com. It opens with https:// in front.</param>
/// <param name="Company">The employer it was made for. On some sites, others use the same account.</param>
/// <param name="Username">If the site wants another name than the email address.</param>
/// <param name="PasswordName">What agents type instead of the password.</param>
public sealed record SiteAccount(
    long Id, string Site, string Company, string Email, string? Username, AccountState State, string PasswordName, string? Note, DateTimeOffset CreatedAt, DateTimeOffset UsedAt)
{
    internal static SiteAccount From(Row row) => new(
        row.Id("id"), row.Text("site"), row.Text("company"), row.Text("email"), row.TextOrNull("username"), row.Choice<AccountState>("state"), row.Text("password_name"),
        row.TextOrNull("note"), row.Time("created_at"), row.Time("used_at"));
}

/// <summary>An account for an agent to use now.</summary>
/// <param name="Password">What to type instead of the password.</param>
/// <param name="ConfirmationLinks">A link to confirm the address has to start with one of these.</param>
public sealed record AccountToUse(string Site, string Email, string? Username, AccountState State, string Password, string? Note, Items<string> ConfirmationLinks);

/// <summary>Which account a job site needs. shared/cases/sites.json has examples.</summary>
public static class AccountSite
{
    /// <summary>Accounts here are for much more than one job, so agents never make or use one, also not to sign in elsewhere.</summary>
    public static readonly Items<string> Never =
    [
        "apple.com", "facebook.com", "github.com", "google.com", "linkedin.com", "live.com", "microsoft.com", "microsoftonline.com", "twitter.com", "x.com",
        "yahoo.com",
    ];

    private static readonly Regex address = Pattern.Loose(@"\Ahttps://((?:[a-z0-9_\-]+\.)+[a-z]{2,})(/[^?#]*)?(\?[^#]*)?(?:#.*)?\z");
    private static readonly Regex workday = Pattern.Loose(@"\A[^.]+\.(wd[0-9]+)\.myworkdayjobs\.com\z");
    private static readonly Regex sharedWorkday = Pattern.Loose(@"\A(wd[0-9]+)\.myworkdaysite\.com\z");
    private static readonly Regex tenant = Pattern.Loose(@"\A(?:/[a-z]{2}-[a-z]{2})?/recruiting/([a-z0-9_\-]+)(?:/.*)?\z");
    private static readonly Regex successFactors = Pattern.Loose(@"\.(successfactors|sapsf)\.(com|eu)\z");
    private static readonly Regex company = Pattern.Loose(@"[?&]company=([a-z0-9_\-]+)");

    /// <summary>The site of a form or a sign-in page, or null if agents can't have an account there. That's its host, unless employers share one.</summary>
    public static string? Of(string url)
    {
        if (address.Match(url) is not { Success: true } parts) return null;
        var host = parts.Groups[1].Value.ToLowerInvariant();
        if (host.StartsWith("www.", StringComparison.Ordinal)) host = host[4..];
        if (Never.Any(name => host == name || host.EndsWith($".{name}", StringComparison.Ordinal))) return null;
        // Each employer on Workday has accounts of its own, on two kinds of addresses.
        if (sharedWorkday.Match(host) is { Success: true } server)
            return tenant.Match(parts.Groups[2].Value) is { Success: true } path ? $"{path.Groups[1].Value.ToLowerInvariant()}.{server.Groups[1].Value}.myworkdayjobs.com" : null;
        // Companies on SuccessFactors share hosts, but not accounts.
        if (successFactors.IsMatch(host))
            return company.Match(parts.Groups[3].Value) is { Success: true } name ? $"{host}/career?company={name.Groups[1].Value}" : null;
        return host;
    }

    /// <summary>What a link in the site's email has to start with.</summary>
    internal static Items<string> Links(string site)
    {
        var host = site.Split('/')[0];
        return [$"https://{host}/", workday.Match(host) is { Success: true } server ? $"https://{server.Groups[1].Value}.myworkdaysite.com/" : $"https://www.{host}/"];
    }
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

    private static bool IsLocked(Db db, Draft draft) => AccountFor(db, draft.FormUrl)?.State == AccountState.Locked;

    /// <summary>The account that was used for a form on the same site before, or else the one on that site.</summary>
    private static SiteAccount? AccountFor(Db db, string form) => AccountSite.Of(form) is not { } site ? null : db.First("""
        SELECT a.* FROM site_accounts a LEFT JOIN site_account_forms f ON f.account_id = a.id AND f.form_site = $site
          WHERE f.form_site IS NOT NULL OR a.site = $site ORDER BY f.form_site IS NULL LIMIT 1
        """, Core.SiteAccount.From, ("site", site));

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
    /// <param name="signIn">The address of the page to sign in or up on, if that's on another site than the form.</param>
    public AccountToUse AccountToUse(long job, string? signIn = null) => Database.Write(db =>
    {
        if (!AgentsMayUseAccounts(db))
            throw new Problem("The user hasn't allowed agents to use accounts. Don't sign in or make one: this application is blocked");
        var draft = Draft(db, job);
        if (draft.State != Core.DraftState.Sending)
            throw new Problem("Only an application that's being sent can get an account. Call start_submission first");
        var known = signIn?.OrNull() is null ? AccountFor(db, draft.FormUrl)?.Site : null;
        if (AccountSite.Of(draft.FormUrl) is not { } form || (known ?? AccountSite.Of(signIn?.OrNull() ?? draft.FormUrl)) is not { } site)
            throw new Problem("Agents can't have an account on this site. Don't sign in or make one: this application is blocked");
        if (AccountOn(db, site) is null) AddAccount(db, site, draft.Company);
        db.Run("UPDATE site_accounts SET used_at = $now WHERE site = $site", ("now", Now), ("site", site));
        var account = AccountOn(db, site)!;
        db.Run("INSERT OR REPLACE INTO site_account_forms (form_site, account_id) VALUES ($form, $account)", ("form", form), ("account", account.Id));
        if (account.State == AccountState.Locked)
            throw new Problem($"The user has to look at this account first. Don't sign in: this application is blocked. {account.Note}".Trim());
        if (Passwords.All().All(item => item.Name != account.PasswordName))
            throw new Problem("The password of this account isn't on this computer. Don't sign in: this application is blocked");
        return new AccountToUse(site, account.Email, account.Username, account.State, account.PasswordName, account.Note,
            AccountSite.Links(site).Concat(AccountSite.Links(form)).Distinct().ToItems());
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
    public SiteAccount SaveAccount(long job, AccountState state, string? note = null, string? username = null) => Database.Write(db =>
    {
        var account = AccountFor(db, Draft(db, job).FormUrl);
        if (account is null) throw new Problem("There is no account for this site. Call get_site_account first");
        if (state == AccountState.New) throw new Problem("Say what came of it: waiting, working or locked");
        if (account.State == AccountState.Locked && state != AccountState.Locked)
            throw new Problem("Only the user can unlock this account, in CV Scout under Accounts");
        if (state == AccountState.Locked && note?.OrNull() is null) throw new Problem("Say in `note` what the site showed, so the user knows what to do");
        db.Run("UPDATE site_accounts SET state = $state, username = coalesce($username, username), note = $note WHERE id = $id", ("state", state.Name()),
            ("username", username?.OrNull()), ("note", note?.OrNull()), ("id", account.Id));
        return SiteAccount(db, account.Id);
    });
}
