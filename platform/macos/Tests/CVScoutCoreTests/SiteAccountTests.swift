import Foundation
import Testing

@testable import CVScoutCore

struct SiteAccountTests {
    let app: Installation
    var store: Store { app.store }

    init() throws { app = try Installation() }

    /// An application that is being sent, to a form at this address.
    private func sending(_ n: Int, _ url: String = "https://acme.wd5.myworkdayjobs.com/Careers/job/1") async throws -> Int64 {
        let job = try app.accepted(n)
        try app.makeResume(job)
        try store.approve([.init(try await store.saveDraft(job: job, formURL: url, answers: [answer]))])
        _ = try store.startSubmission(job: job)
        return job
    }

    private func names() throws -> [String] { try SitePasswords(file: store.folders.passwords).all().map(\.name) }

    @Test func nothingHappensUnlessTheUserAllowsIt() async throws {
        let job = try await sending(1)
        #expect(try !store.agentsMayUseAccounts())
        await expectRefused("hasn't allowed") { _ = try store.accountToUse(job: job) }
        try store.letAgentsUseAccounts(true)
        _ = try store.accountToUse(job: job)
        try store.letAgentsUseAccounts(false)
        await expectRefused("hasn't allowed") { _ = try store.accountToUse(job: job) }
        #expect(try store.siteAccounts().count == 1)
    }

    @Test func onlyAnApprovedApplicationOnASupportedSiteGetsOne() async throws {
        try store.letAgentsUseAccounts(true)
        let job = try app.accepted(1)
        try app.makeResume(job)
        let draft = try await store.saveDraft(job: job, formURL: "https://acme.wd5.myworkdayjobs.com/x", answers: [answer])
        await expectRefused("being sent") { _ = try store.accountToUse(job: job) }
        try store.approve([.init(draft)])
        await expectRefused("being sent") { _ = try store.accountToUse(job: job) }
        let other = try await sending(2, "https://www.linkedin.com/jobs/1")
        await expectRefused("on this site") { _ = try store.accountToUse(job: other) }
        #expect(try store.siteAccounts().isEmpty)
    }

    @Test func applicationsToOneEmployerShareAnAccount() async throws {
        try store.letAgentsUseAccounts(true)
        let first = try await sending(1), second = try await sending(2, "https://wd5.myworkdaysite.com/recruiting/acme/x")
        let third = try await sending(3, "https://other.wd5.myworkdayjobs.com/x")
        let new = try store.accountToUse(job: first)
        #expect(new.state == .new && new.email == "sam@example.com" && new.site == "acme.wd5.myworkdayjobs.com")
        #expect(new.confirmationLinks == ["https://acme.wd5.myworkdayjobs.com/", "https://wd5.myworkdaysite.com/"])
        try store.saveAccount(job: first, .working)
        let again = try store.accountToUse(job: second)
        #expect(again.state == .working && again.password == new.password)
        let other = try store.accountToUse(job: third)
        #expect(other.password != new.password && other.state == .new)
        #expect(try store.password(ofAccount: store.siteAccounts()[0].id) != store.password(ofAccount: store.siteAccounts()[1].id))
    }

    @Test func anAccountCanBeElsewhereThanTheForm() async throws {
        try store.letAgentsUseAccounts(true)
        let first = try await sending(1, "https://careers.acme.com/1"), second = try await sending(2, "https://careers.acme.com/2")
        let other = try await sending(3, "https://jobs.globex.com/1")
        await expectRefused("on this site") { try store.accountToUse(job: first, signIn: "https://accounts.google.com/signin") }
        let made = try store.accountToUse(job: first, signIn: "https://login.example.com/acme")
        #expect(made.site == "login.example.com")
        #expect(
            made.confirmationLinks == ["https://login.example.com/", "https://www.login.example.com/", "https://careers.acme.com/", "https://www.careers.acme.com/"])
        try store.saveAccount(job: first, .working, username: "samdoe")
        try store.saveAccount(job: first, .working)
        // The next form there needs no address for it, and another employer can share it.
        let again = try store.accountToUse(job: second)
        #expect(again.password == made.password && again.username == "samdoe" && again.state == .working)
        #expect(try store.accountToUse(job: other, signIn: "https://login.example.com/globex").password == made.password)
        try store.forgetAccount(try store.siteAccounts()[0].id)
        #expect(try store.accountToUse(job: second).site == "careers.acme.com")
    }

    @Test func aLockedAccountWaitsForTheUser() async throws {
        try store.letAgentsUseAccounts(true)
        let job = try await sending(1)
        await expectRefused("get_site_account") { try store.saveAccount(job: job, .working) }
        _ = try store.accountToUse(job: job)
        await expectRefused("note") { try store.saveAccount(job: job, .locked) }
        await expectRefused("what came of it") { try store.saveAccount(job: job, .new) }
        try store.saveAccount(job: job, .locked, note: "The address already has an account")
        await expectRefused("already has an account") { _ = try store.accountToUse(job: job) }
        await expectRefused("Only the user") { try store.saveAccount(job: job, .working) }
        try store.unlockAccount(store.siteAccounts()[0].id)
        #expect(try store.accountToUse(job: job).state == .working)
    }

    @Test func passwordsAreMadeAheadAndNeverUsedTwice() async throws {
        // The browser reads the file when it starts, so an account has to get a password that was there before.
        let before = try names()
        #expect(before.count == SitePasswords.spare && Set(before).count == before.count)
        try store.letAgentsUseAccounts(true)
        let job = try await sending(1)
        let name = try store.accountToUse(job: job).password
        #expect(name == before[0])
        #expect(try names().count == SitePasswords.spare + 1 && names().prefix(before.count) == before[...])

        try store.forgetAccount(store.siteAccounts()[0].id)
        #expect(try !names().contains(name))
        #expect(try store.accountToUse(job: job).password == before[1])
    }

    @Test func passwordsSuitSitesAndStayPrivate() throws {
        let all = try SitePasswords(file: store.folders.passwords).all()
        for (name, password) in all {
            #expect(name.wholeMatch(of: /CV_SCOUT_PASSWORD_[a-z0-9]{10}/) != nil && password.wholeMatch(of: /[A-Za-z0-9!@*_\-]{20}/) != nil)
            for kind in [/[a-z]/, /[A-Z]/, /[0-9]/, /[!@*_\-]/] { #expect(password.contains(kind)) }
        }
        #expect(Set(all.map(\.password)).count == all.count)
        let rights = try FileManager.default.attributesOfItem(atPath: store.folders.passwords.path)[.posixPermissions] as? Int
        #expect(rights == 0o600)
    }

    @Test func aLostPasswordIsNoticed() async throws {
        try store.letAgentsUseAccounts(true)
        let job = try await sending(1)
        _ = try store.accountToUse(job: job)
        try FileManager.default.removeItem(at: store.folders.passwords)
        await expectRefused("isn't on this computer") { _ = try store.accountToUse(job: job) }
        await expectRefused("isn't on this computer") { _ = try store.password(ofAccount: store.siteAccounts()[0].id) }
    }

    @Test func theExportHasNoAccountsAndAnImportKeepsThem() async throws {
        try store.letAgentsUseAccounts(true)
        _ = try store.accountToUse(job: try await sending(1))
        let file = app.folder.appending(path: "all.cvscout")
        try store.exportEverything(to: file)
        try store.importEverything(from: file)
        #expect(try store.siteAccounts().count == 1 && store.agentsMayUseAccounts())

        let other = try Installation(isSetUp: false)
        try other.store.importEverything(from: file)
        #expect(try other.store.siteAccounts().isEmpty && !other.store.agentsMayUseAccounts())
    }

    @Test func applicationsThatOnlyNeedAnAccountCanGoToAgents() async throws {
        func blocked(_ n: Int, _ blocker: String, _ url: String = "https://acme.wd5.myworkdayjobs.com/x", missing: [MissingAnswer] = []) async throws -> Int64 {
            let job = try app.accepted(n)
            try app.makeResume(job)
            try await store.saveDraft(job: job, formURL: url, answers: [answer], missing: missing, blocker: blocker)
            return job
        }
        let ready = try await blocked(1, "Workday needs an account before the form shows.")
        let asks = try await blocked(2, "You have to sign in first.", missing: [notice])
        let captcha = try await blocked(3, "Signing up has a CAPTCHA.")
        _ = try await blocked(4, "It needs an account.", "https://www.linkedin.com/jobs")
        func found() throws -> [Draft] { try store.database.read(store.draftsForAccounts) }
        #expect(try found().isEmpty)
        await expectRefused("allowed") { try store.letAgentsSignIn([.init(try store.draft(forJob: ready))]) }

        try store.letAgentsUseAccounts(true)
        #expect(try Set(found().map(\.jobId)) == [ready, asks])
        try await store.database.write { try $0.execute(sql: """
            INSERT INTO site_accounts (site, company, email, password_name, state, created_at, used_at)
              VALUES ('acme.wd5.myworkdayjobs.com', 'Acme', 'sam@example.com', 'CV_SCOUT_PASSWORD_x', 'locked', 0, 0)
            """) }
        #expect(try found().isEmpty)
        await expectRefused("needs you first") { try store.letAgentsSignIn([.init(try store.draft(forJob: ready))]) }
        try store.unlockAccount(try #require(try store.siteAccounts().first).id)
        let shown = try found().map(Store.Shown.init)
        try store.letAgentsSignIn(shown)
        #expect(try app.progress(ready) == .toApprove && app.progress(asks) == .needsYou && app.progress(captcha) == .needsYou)
        #expect(try store.draft(forJob: asks).blocker == nil && store.draft(forJob: asks).blockerKind == nil && found().isEmpty)
        await expectRefused("has changed") { try store.letAgentsSignIn(shown) }
    }
}
