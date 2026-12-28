import Foundation
import GRDB

/// How far an account on a job site is.
public enum AccountState: String, Codable, Sendable, CaseIterable {
    /// An agent was given it to sign up with, and hasn't said yet what came of it.
    case new
    /// The site sent an email with a link to confirm the address.
    case waiting
    case working
    /// Agents leave it alone until the user has looked at it.
    case locked
}

/// The user's account on one job site, which an agent made. Its password isn't here, only which one it is.
public struct SiteAccount: StoredRow, Identifiable, Equatable, Hashable {
    public let id: Int64
    /// Where one signs in, such as careers.acme.com. It opens with https:// in front.
    public let site: String
    /// The employer it was made for. On some sites, others use the same account.
    public let company: String
    public let email: String
    /// If the site wants another name than the email address.
    public let username: String?
    public let state: AccountState
    /// What agents type instead of the password.
    public let passwordName: String
    public let note: String?
    public let createdAt: Date
    public let usedAt: Date
}

/// Which account a job site needs. shared/cases/sites.json has examples.
public enum AccountSite {
    /// Accounts here are for much more than one job, so agents never make or use one, also not to sign in elsewhere.
    public static let never = [
        "apple.com", "facebook.com", "github.com", "google.com", "linkedin.com", "live.com", "microsoft.com", "microsoftonline.com", "twitter.com", "x.com",
        "yahoo.com",
    ]

    /// The site of a form or a sign-in page, or nil if agents can't have an account there. That's its host, unless employers share one.
    public static func of(_ url: String) -> String? {
        let address = /https:\/\/((?:[a-z0-9_\-]+\.)+[a-z]{2,})(\/[^?#]*)?(\?[^#]*)?(?:#.*)?/.ignoresCase()
        guard let parts = url.wholeMatch(of: address) else { return nil }
        var host = parts.1.lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if never.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) { return nil }
        // Each employer on Workday has accounts of its own, on two kinds of addresses.
        if let server = host.wholeMatch(of: /(wd[0-9]+)\.myworkdaysite\.com/) {
            let path = /(?:\/[a-z]{2}-[a-z]{2})?\/recruiting\/([a-z0-9_\-]+)(?:\/.*)?/.ignoresCase()
            return (parts.2 ?? "").wholeMatch(of: path).map { "\($0.1.lowercased()).\(server.1).myworkdayjobs.com" }
        }
        // Companies on SuccessFactors share hosts, but not accounts.
        if host.contains(/\.(successfactors|sapsf)\.(com|eu)$/) {
            return (parts.3 ?? "").firstMatch(of: /[?&]company=([A-Za-z0-9_\-]+)/).map { "\(host)/career?company=\($0.1)" }
        }
        return host
    }

    /// What a link in the site's email has to start with.
    static func links(_ site: String) -> [String] {
        let host = site.prefix { $0 != "/" }
        let workday = host.wholeMatch(of: /[^.]+\.(wd[0-9]+)\.myworkdayjobs\.com/).map { "https://\($0.1).myworkdaysite.com/" }
        return ["https://\(host)/", workday ?? "https://www.\(host)/"]
    }
}

/// An account for an agent to use now.
public struct AccountToUse: Sendable {
    public let site: String
    public let email: String
    public let username: String?
    public let state: AccountState
    /// What to type instead of the password.
    public let password: String
    public let note: String?
    /// A link to confirm the address has to start with one of these.
    public let confirmationLinks: [String]
}

extension Store {
    private var passwords: SitePasswords { SitePasswords(file: folders.passwords) }

    // MARK: - For the user

    /// Whether agents may make accounts, accept a site's terms for them, and sign in. Only the user can change it.
    public func agentsMayUseAccounts() throws -> Bool { try database.read(agentsMayUseAccounts) }

    public func agentsMayUseAccounts(_ db: Database) throws -> Bool { try Bool.fetchOne(db, sql: "SELECT allowed FROM site_account_rules") ?? false }

    public func letAgentsUseAccounts(_ allowed: Bool) throws {
        try database.write { db in
            if allowed { try self.fillPasswords(db) }
            try db.execute(sql: "UPDATE site_account_rules SET allowed = ?", arguments: [allowed])
        }
    }

    public func siteAccounts(_ db: Database) throws -> [SiteAccount] {
        try SiteAccount.fetchAll(db, sql: "SELECT * FROM site_accounts ORDER BY company COLLATE NOCASE, site")
    }

    public func siteAccounts() throws -> [SiteAccount] { try database.read(siteAccounts) }

    private func siteAccount(_ db: Database, _ id: Int64) throws -> SiteAccount {
        guard let account = try SiteAccount.fetchOne(db, sql: "SELECT * FROM site_accounts WHERE id = ?", arguments: [id]) else {
            throw Problem.notFound("There is no such account any more")
        }
        return account
    }

    /// For the user only. No tool gives it to an agent.
    public func password(ofAccount id: Int64) throws -> String {
        let name = try database.read { try self.siteAccount($0, id) }.passwordName
        guard let found = try passwords.all().first(where: { $0.name == name }) else {
            throw Problem.notFound("The password of this account isn't on this computer any more")
        }
        return found.password
    }

    /// The user looked at a locked account, so agents can sign in again.
    public func unlockAccount(_ id: Int64) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE site_accounts SET state = 'working', note = NULL WHERE id = ? AND state = 'locked'", arguments: [id])
        }
    }

    /// Forget an account and its password. The site still has it.
    public func forgetAccount(_ id: Int64) throws {
        try database.write { db in
            let account = try self.siteAccount(db, id)
            try db.execute(sql: "DELETE FROM site_accounts WHERE id = ?", arguments: [id])
            try self.passwords.remove(account.passwordName)
        }
    }

    /// Before the browser of an agent starts, because it needs the file.
    func fillPasswords(_ db: Database) throws {
        try passwords.fill(besides: Set(String.fetchAll(db, sql: "SELECT password_name FROM site_accounts")))
    }

    /// Applications that were left to the user because the site wants an account, which agents can have there now.
    public func draftsForAccounts(_ db: Database) throws -> [Draft] {
        guard try agentsMayUseAccounts(db) else { return [] }
        return try drafts(db).filter { try $0.needsOnlyAnAccount && self.account(db, forForm: $0.formUrl)?.state != .locked }
    }

    /// The user lets agents send these after all. They still have to be approved.
    public func letAgentsSignIn(_ batch: [Shown]) throws {
        try database.write { db in
            guard try self.agentsMayUseAccounts(db) else { throw Problem.invalid("Agents aren't allowed to use accounts") }
            for item in batch {
                let draft = try self.draft(db, item.job)
                guard draft.version == item.version, draft.needsOnlyAnAccount else {
                    throw Problem.invalid("The application to \(draft.company) has changed. Look at it again first")
                }
                if try self.account(db, forForm: draft.formUrl)?.state == .locked {
                    throw Problem.invalid("The account at \(draft.company) needs you first. Look at it under Accounts")
                }
                try db.execute(
                    sql: """
                        UPDATE drafts SET blocker = NULL, blocker_kind = NULL, note = NULL, state = ?, version = version + 1, updated_at = ? WHERE job_id = ?
                        """, arguments: [draft.missing.isEmpty ? "ready" : "needs_user", self.now.micros, item.job])
            }
        }
    }

    // MARK: - For agents

    /// The account that was used for a form on the same site before, or else the one on that site.
    private func account(_ db: Database, forForm url: String) throws -> SiteAccount? {
        guard let site = AccountSite.of(url) else { return nil }
        return try SiteAccount.fetchOne(
            db,
            sql: """
                SELECT a.* FROM site_accounts a LEFT JOIN site_account_forms f ON f.account_id = a.id AND f.form_site = :site
                  WHERE f.form_site IS NOT NULL OR a.site = :site ORDER BY f.form_site IS NULL LIMIT 1
                """, arguments: ["site": site])
    }

    /// The account for an application that is being sent. The first time there, that's a new one to sign up with.
    ///
    /// - Parameter signIn: The address of the page to sign in or up on, if that's on another site than the form.
    public func accountToUse(job jobID: Int64, signIn: String? = nil) throws -> AccountToUse {
        try database.write { db in
            guard try self.agentsMayUseAccounts(db) else {
                throw Problem.invalid("The user hasn't allowed agents to use accounts. Don't sign in or make one: this application is blocked")
            }
            let draft = try self.draft(db, jobID)
            guard draft.state == .sending else {
                throw Problem.invalid("Only an application that's being sent can get an account. Call start_submission first")
            }
            let known = try signIn?.orNil == nil ? self.account(db, forForm: draft.formUrl)?.site : nil
            guard let form = AccountSite.of(draft.formUrl), let site = known ?? AccountSite.of(signIn?.orNil ?? draft.formUrl) else {
                throw Problem.invalid("Agents can't have an account on this site. Don't sign in or make one: this application is blocked")
            }
            let find = "SELECT * FROM site_accounts WHERE site = ?"
            if try SiteAccount.fetchOne(db, sql: find, arguments: [site]) == nil { try self.addAccount(db, site, company: draft.company) }
            try db.execute(sql: "UPDATE site_accounts SET used_at = ? WHERE site = ?", arguments: [self.now.micros, site])
            let account = try SiteAccount.fetchOne(db, sql: find, arguments: [site])!
            try db.execute(sql: "INSERT OR REPLACE INTO site_account_forms (form_site, account_id) VALUES (?, ?)", arguments: [form, account.id])
            if account.state == .locked {
                throw Problem.invalid("The user has to look at this account first. Don't sign in: this application is blocked. \(account.note ?? "")".trimmed)
            }
            guard try self.passwords.all().contains(where: { $0.name == account.passwordName }) else {
                throw Problem.invalid("The password of this account isn't on this computer. Don't sign in: this application is blocked")
            }
            return AccountToUse(
                site: site, email: account.email, username: account.username, state: account.state, password: account.passwordName, note: account.note,
                confirmationLinks: (AccountSite.links(site) + AccountSite.links(form)).unique)
        }
    }

    private func addAccount(_ db: Database, _ site: String, company: String) throws {
        guard let email = try ExperienceLayout.contact(self.newest(db, .experience))["Email"] else {
            throw Problem.invalid("The experience document has no email address to sign up with")
        }
        try fillPasswords(db)
        let used = try Set(String.fetchAll(db, sql: "SELECT password_name FROM site_accounts"))
        // The oldest, because the agent's browser may have started a while ago.
        guard let password = try passwords.all().first(where: { !used.contains($0.name) }) else {
            throw Problem.invalid("There is no password left for a new account")
        }
        try db.execute(
            sql: "INSERT INTO site_accounts (site, company, email, password_name, created_at, used_at) VALUES (?, ?, ?, ?, ?, ?)",
            arguments: [site, company, email, password.name, now.micros, now.micros])
        try fillPasswords(db)
    }

    /// What came of signing up or in, for the site of an application's form.
    @discardableResult
    public func saveAccount(job jobID: Int64, _ state: AccountState, username: String? = nil, note: String? = nil) throws -> SiteAccount {
        try database.write { db in
            guard let account = try self.account(db, forForm: try self.draft(db, jobID).formUrl) else {
                throw Problem.notFound("There is no account for this site. Call get_site_account first")
            }
            if state == .new { throw Problem.invalid("Say what came of it: waiting, working or locked") }
            if account.state == .locked, state != .locked { throw Problem.invalid("Only the user can unlock this account, in CV Scout under Accounts") }
            if state == .locked, note?.orNil == nil { throw Problem.invalid("Say in `note` what the site showed, so the user knows what to do") }
            try db.execute(sql: "UPDATE site_accounts SET state = ?, username = coalesce(?, username), note = ? WHERE id = ?",
                arguments: [state.rawValue, username?.orNil, note?.orNil, account.id])
            return try self.siteAccount(db, account.id)
        }
    }
}

extension Draft {
    /// Whether the first thing in an agent's way is an account that it can have. Another blocker may still come after that.
    public var needsOnlyAnAccount: Bool { state == .needsUser && blockerKind == .accountNeeded && AccountSite.of(formUrl) != nil }
}
