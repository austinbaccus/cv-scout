import Foundation
import Testing

@testable import CVScoutCore

struct ApplicationTests {
    let app: Installation
    var store: Store { app.store }

    init() throws { app = try Installation() }

    private func apply(_ n: Int = 1) throws -> Application {
        try store.savePostings([posting(n)])
        return try store.addApplication(job: app.id(n))
    }

    @Test func theStageStaysAfterARejection() async throws {
        let id = try apply().id
        #expect(try store.changeApplication(id, stage: .round3).outcome == .interviewing)
        await expectRefused("no offer") { try store.changeApplication(id, outcome: .noInterview) }
        let done = try store.changeApplication(id, outcome: .noOffer)
        #expect(done.stage == .round3 && done.outcome == .noOffer && done.events.map(\.stage) == [.applied, .round3, .round3])
        #expect(try store.applications(.active).isEmpty && store.applications(.decided).count == 1)
    }

    @Test func undoingReturnsTheJobToTheQueue() async throws {
        let application = try apply()
        await expectRefused("already an application") { try store.addApplication(job: application.jobId) }
        #expect(try app.queue(.accepted) == [])
        try store.removeApplication(application.id)
        #expect(try app.queue(.accepted) == [1])
    }

    @Test func stats() throws {
        let first = try apply(1), second = try apply(2)
        _ = try apply(3)
        try store.changeApplication(first.id, stage: .round2)
        try store.changeApplication(first.id, outcome: .offer)
        try store.changeApplication(second.id, outcome: .noInterview)
        let stats = try store.stats(in: TimeZone(identifier: "America/Los_Angeles")!)
        #expect(stats.applications == 3 && stats.applicationsThisWeek == 3 && stats.interviews == 1 && stats.outcomes[.offer] == 1)
        #expect(Stage.allCases.map { stats.reached[$0] } == [3, 1, 1, 1, 0, 0, 0, 0])
        #expect(stats.perDay == [.init(date: stats.today, count: 3)])
    }

    @Test func resumesStayInsideTheirFolder() async throws {
        try FileManager.default.createDirectory(at: store.folders.resumes, withIntermediateDirectories: true)
        try pdf.write(to: store.folders.resumes.appending(path: "acme.pdf"))
        #expect(store.resumeFiles().map(\.name) == ["acme.pdf"])
        #expect(try Data(contentsOf: store.resumeFile("acme.pdf")) == pdf)
        for name in ["../data.sqlite", "../../etc/passwd", "", ".", "none.pdf"] {
            await expectRefused("No resume called") { _ = try store.resumeFile(name) }
        }
        let job = try app.accepted()
        await expectRefused("No resume called") { try store.addApplication(job: job, resume: "none.pdf") }
    }

    @Test func aJobSaysWhichResumeWasSent() throws {
        let job = try app.accepted(1)
        try app.makeResume(job)
        #expect(try store.job(job).sentResume == nil)
        let application = try store.addApplication(job: job)
        let file = try #require(try store.resume(forJob: job)?.file)
        var applied = JobQuery(.all)
        applied.stage = .applied
        #expect(try store.job(job).sentResume == file && store.jobs(applied).items.map(\.sentResume) == [file])
        // It stays when there is an answer.
        for outcome in [Outcome.noInterview, .withdrawn, .offer] {
            try store.changeApplication(application.id, outcome: outcome)
            #expect(try store.job(job).sentResume == file)
        }
        #expect(try store.job(apply(2).jobId).sentResume == nil)
    }

    // MARK: From accepted to sent

    @Test func aJobGoesFromAcceptedToSent() async throws {
        let job = try app.accepted()
        #expect(try app.progress(job) == .needsResume && app.needing(.resume) == [job])
        await expectRefused("resume first") { try await app.prepare(job) }

        try store.saveResume(job: job, content: "{}")
        #expect(try app.progress(job) == .makingResume && app.needing(.resume) == [])
        try store.finishResume(store.resumesToMake().items[0].id, .problems(["Too long"]))
        #expect(try app.progress(job) == .resumeProblem && store.jobsNeeding(.resume).items[0].resumeProblems == ["Too long"])
        try app.makeResume(job)
        let resume = try #require(try store.resume(forJob: job))
        #expect(resume.state == .ready && resume.pageFill == 90)
        #expect(try #require(resume.file).hasSuffix("-acme-software-engineer-2-\(resume.id)/Sam-Doe-Resume-Acme.pdf"))

        #expect(try app.progress(job) == .resumeReady && app.needing(.prepare) == [job])
        let draft = try await app.prepare(job)
        #expect(try app.progress(job) == .toApprove && app.needing(.submit) == [])
        await expectRefused("hasn't approved") { _ = try store.startSubmission(job: job) }
        try store.approve([.init(draft)])
        #expect(try app.progress(job) == .approved && app.needing(.submit) == [job])

        let started = try store.startSubmission(job: job)
        #expect(started.answers == [answer] && started.resume == resume.file)
        #expect(try app.progress(job) == .sending)
        await expectRefused { _ = try store.startSubmission(job: job) }
        #expect(try store.finishSubmission(job: job, .sent, note: "Thanks for applying").progress == .applied)
        let application = try #require(try store.applications().first)
        #expect(application.resume == resume.file && application.notes.contains("Thanks for applying"))
        #expect(try store.drafts().isEmpty && store.jobs().total == 0)

        // Undoing it never leaves an approval behind.
        try store.removeApplication(application.id)
        #expect(try app.progress(job) == .toApprove)
    }

    @Test func agentsFindAnApplicationByItsCompanyTitleOrNotes() throws {
        try store.savePostings([posting(1)])
        let application = try store.addApplication(job: app.id(1), notes: "Sent by an agent.")
        let company = application.company.uppercased(), word = try #require(application.title.split(separator: " ").first)
        #expect(try store.searchApplications("\(word) \(company)") == [application] && store.searchApplications("") == [application])
        #expect(try store.searchApplications("Email 20", in: .all).isEmpty && store.searchApplications("\(company) nothing").isEmpty)
        let changed = try store.changeApplication(application.id, outcome: .noInterview, notes: "\(application.notes)\nEmail 2026-03-14: Turned down.")
        #expect(try store.searchApplications("Email 20", in: .all) == [changed] && store.searchApplications(company).isEmpty)
    }

    @Test func aJobNeedsNoDecisionOrRatingToBeSent() async throws {
        try store.savePostings([posting(1)])
        let job = try app.id(1)
        #expect(try store.job(job).status == .new && app.needing(.resume) == [job])
        try app.makeResume(job)
        // It isn't to review any more, so no agent turns it down halfway. Nobody decided on it either.
        #expect(try app.queue(.new) == [] && store.job(job).status == .accepted && store.job(job).decidedBy == nil)
        #expect(try app.needing(.prepare) == [job])
        let draft = try await app.prepare(job)
        await expectRefused("hasn't approved") { _ = try store.startSubmission(job: job) }
        try store.approve([.init(draft)])
        #expect(try app.needing(.submit) == [job])
        _ = try store.startSubmission(job: job)
        #expect(try store.finishSubmission(job: job, .sent, note: "Thanks").progress == .applied && store.job(job).fit == 0)
    }

    @Test func resumesAreMadeForTheBestFitFirst() async throws {
        try store.savePostings((1...8).map { posting($0, company: "Company \($0)") } + (11...23).map { posting($0, company: "Big") })
        let ids = try (0...23).map { [9, 10, 0].contains($0) ? 0 : try app.id($0) }
        for (n, fit) in [(1, 3), (2, 5), (3, 2), (4, 4), (5, 1), (6, 5), (7, 4)] { try store.rate(ids[n], fit: fit, by: .agent) }
        try store.judge(ids[5], accept: true, by: .user)
        try store.judge(ids[2], accept: true, by: .agent, rank: 4)
        try store.judge(ids[6], accept: false, by: .user)
        // The user's pick comes first, bad fits stay out, and of a company's unrated jobs only twelve are in play.
        #expect(try app.needing(.resume) == ([5, 2, 7, 4, 1] + (12...23).reversed() + [8]).map { ids[$0] })
        await expectRefused("turned down") { try store.saveResume(job: ids[6], content: "{}") }
        // What was started goes before everything, and a bad fit can have a resume when the user asks for one.
        try app.makeResume(ids[3], .improve)
        #expect(try app.needing(.resume).first == ids[3])
    }

    @Test func theUserAnswersWhatIsMissing() async throws {
        let job = try app.accepted()
        try app.makeResume(job)
        var draft = try await app.prepare(job, missing: [notice, MissingAnswer(question: "Pronouns?", required: false)])
        #expect(try app.progress(job) == .needsYou)
        await expectRefused("has changed") { try store.approve([.init(draft)]) }
        let old = draft.version
        draft = try store.answerDraft(job: job, version: old, answers: ["Notice period?": "", "Pronouns?": ""])
        #expect(draft.missing.map(\.question) == ["Notice period?"])
        await expectRefused("has changed") { try store.answerDraft(job: job, version: old, answers: [:]) }
        draft = try store.answerDraft(job: job, version: draft.version, answers: ["notice period": "None", answer.question: "Yes, I am"])
        #expect(draft.state == .ready && draft.answers.map(\.answer) == ["Yes, I am", "None"] && draft.answers.allSatisfy { $0.source == .user })
        #expect(try Set(store.savedAnswers().map(\.question)) == ["Notice period?", answer.question])
        // Preparing it again keeps the user's words.
        let again = try await app.prepare(job, missing: [notice])
        #expect(again.missing.isEmpty && again.answers.map(\.answer) == ["Yes, I am", "None"])
    }

    @Test func anApprovalCoversOnlyWhatWasShown() async throws {
        let job = try app.accepted()
        try app.makeResume(job)
        let old = try await app.prepare(job)
        var other = answer
        other.answer = "Of course"
        let new = try await app.prepare(job, answers: [other])
        await expectRefused("has changed") { try store.approve([.init(old)]) }
        try store.approve([.init(new)])
        try app.makeResume(job)
        #expect(try app.progress(job) == .toApprove)
        await expectRefused("has changed") { try store.approve([.init(new)]) }
        try store.approve([.init(store.drafts()[0])])
        try store.sendBackResume(job: job, feedback: "Mention MCP")
        #expect(try app.progress(job) == .needsResume && store.jobsNeeding(.resume).items[0].resumeFeedback == "Mention MCP")
        await expectRefused { _ = try store.startSubmission(job: job) }
        // The wish stays with the next version, until one is finished.
        #expect(try store.saveResume(job: job, content: "{}").feedback == "Mention MCP")
    }

    @Test func aBatchIsApprovedWholeOrNotAtAll() async throws {
        let jobs = [try app.accepted(1), try app.accepted(2)]
        for job in jobs { try app.makeResume(job) }
        let first = try await app.prepare(jobs[0]), second = try await app.prepare(jobs[1])
        await expectRefused { try store.approve([.init(first), .init(job: jobs[1], version: 9)]) }
        #expect(try jobs.map(app.progress) == [.toApprove, .toApprove])
        try store.approve([.init(first), .init(second)])
        #expect(try store.takeBackApproval(job: jobs[0]).state == .ready)
        await expectRefused("Too late") { try store.takeBackApproval(job: jobs[0]) }
        try store.judge(jobs[1], accept: false, by: .user)
        #expect(try app.needing(.submit) == [])
        await expectRefused("turned down") { _ = try store.startSubmission(job: jobs[1]) }
    }

    @Test func anUnknownResultIsNeverSentAgainByAnAgent() async throws {
        let job = try await app.approved()
        _ = try store.startSubmission(job: job)
        try store.finishSubmission(job: job, .unknown, note: "The page went blank")
        #expect(try app.progress(job) == .checkSent && app.needing(.submit) == [])
        await expectRefused { _ = try store.startSubmission(job: job) }
        await expectRefused { try store.saveResume(job: job, content: "{}") }
        await expectRefused { try await app.prepare(job) }
        await expectRefused { try store.finishSubmission(job: job, .sent, note: "x") }
        #expect(try store.drafts().count == 1)
        try store.settleSubmission(job: job, sent: false)
        #expect(try app.progress(job) == .toApprove)
    }

    @Test func aRunThatStoppedHalfwayHasToBeChecked() async throws {
        let job = try await app.approved()
        _ = try store.startSubmission(job: job)
        await expectRefused("nothing to check") { try store.settleSubmission(job: job, sent: true) }
        app.wait(31 * 60)
        #expect(try app.progress(job) == .checkSent)
        try store.settleSubmission(job: job, sent: true)
        #expect(try app.progress(job) == .applied && store.applications().count == 1)
    }

    @Test func anApplicationThatCouldNotBeSentComesBack() async throws {
        var jobs: [Int64] = []
        for n in 1...3 { jobs.append(try await app.approved(n)) }
        for job in jobs { _ = try store.startSubmission(job: job) }
        try store.finishSubmission(job: jobs[0], .notSent, note: "New question", missing: [notice])
        try store.finishSubmission(job: jobs[1], .notSent, note: "A CAPTCHA", blocked: true)
        try store.finishSubmission(job: jobs[2], .notSent, note: "The site was down")
        #expect(try jobs.map(app.progress) == [.needsYou, .needsYou, .toApprove])
        #expect(try store.applications(.all).isEmpty)
        try store.discardDraft(job: jobs[1])
        #expect(try app.progress(jobs[1]) == .resumeReady)
    }

    @Test func everyApplicationThatWaitsSaysWhatItNeeds() async throws {
        let jobs = try await [app.approved(1), app.approved(2), app.approved(3), app.approved(4), app.approved(5)]
        for job in jobs.dropLast() { _ = try store.startSubmission(job: job) }
        try store.finishSubmission(job: jobs[0], .unknown, note: "The page went blank")
        try store.finishSubmission(job: jobs[1], .notSent, note: "New question", missing: [notice])
        // The agent's word counts for more than the text, and a blocker for more than a question.
        try store.finishSubmission(job: jobs[2], .notSent, note: "Sign in first", missing: [notice], blockerKind: .applicationLimit)
        try store.finishSubmission(job: jobs[3], .notSent, note: "Sign in first", blocked: true)
        let needs: [Attention?] = [.checkSent, .questions, .applicationLimit, .accountNeeded, nil]
        #expect(try jobs.map { try store.job($0).attention } == needs && jobs.map { try store.draft(forJob: $0).attention } == needs)
        await expectRefused("isn't being sent") { try store.finishSubmission(job: jobs[0], .notSent, note: "x", blockerKind: .other) }

        var query = JobQuery(.all)
        (query.stage, query.sort) = (.needsAttention, .progress)
        #expect(try app.queue(query) == [4, 3, 2, 1] && store.jobsPerStage()[.needsAttention] == 4)
        #expect(try store.drafts().sorted { $0.standing < $1.standing }.map(\.jobId) == [3, 2, 1, 4, 0].map { jobs[$0] })
        query.attention = .questions
        #expect(try app.queue(query) == [2])

        // Preparing it again takes the old kind away.
        #expect(try await app.prepare(jobs[3]).attention == nil)
        await expectRefused("in the way") {
            try await store.saveDraft(job: jobs[3], formURL: "https://a.com", answers: [answer], blockerKind: .other)
        }
    }

    @Test func applyingByHandWhileAnAgentSends() async throws {
        let job = try await app.approved()
        _ = try store.startSubmission(job: job)
        try store.addApplication(job: job)
        try store.finishSubmission(job: job, .sent, note: "Thanks")
        #expect(try store.applications().count == 1)
    }

    @Test func applicationsAtTheSameCompanyAreCounted() async throws {
        _ = try await app.approved(1)
        let second = try app.accepted(2, company: "ACME")
        _ = try app.accepted(3, company: "Beta")
        let counts = try Dictionary(uniqueKeysWithValues: store.jobsNeeding(.resume).items.map { ($0.job.id, $0.othersAtCompany) })
        #expect(counts[second] == 1 && counts.values.reduce(0, +) == 1)
    }

    @Test func anUnwritableResumeFolderIsReported() throws {
        try Data().write(to: store.folders.resumes)
        let job = try app.accepted()
        try app.makeResume(job)
        #expect(try app.progress(job) == .resumeProblem)
        #expect(try #require(try store.resume(forJob: job)).problems[0].contains("can't write"))
    }

    @Test func badResumesAreRefused() async throws {
        let job = try app.accepted()
        await expectRefused("JSON") { try store.saveResume(job: job, content: "[1]") }
        let id = try store.saveResume(job: job, content: "{}").id
        await expectRefused("isn't a PDF") { try store.finishResume(id, .pdf(Data("<html>".utf8), pageFill: nil)) }
        await expectRefused("problems") { try store.finishResume(id, .problems([])) }
        #expect(try app.progress(job) == .makingResume)
    }

    @Test func aNameWithAccentsGivesAReadableFileName() throws {
        try store.saveDocument(.experience, text: experience.replacing("Sam Doe", with: "Zoë Núñez"))
        let job = try app.accepted(1, company: "Käse & Co.")
        try app.makeResume(job)
        #expect(try #require(try store.resume(forJob: job)?.file).hasSuffix("/Zoe-Nunez-Resume-K-se-Co.pdf"))
    }

    @Test func sortingAndFilteringByProgress() throws {
        let first = try app.accepted(1)
        _ = try app.accepted(2)
        try app.makeResume(first)
        var query = JobQuery()
        query.sort = .progress
        #expect(try app.queue(query) == [2, 1])
        query.descending = true
        #expect(try app.queue(query) == [1, 2])
        query.progress = .resumeReady
        #expect(try app.queue(query) == [1])
    }

    @Test func privateRepositoriesAreNeverLinked() async throws {
        struct Down: Error {}
        let app = try Installation(
            links: LinkChecker { url in
                if url.path.contains("down") { throw Down() }
                return url.path.contains("open") ? 200 : 404
            })
        let job = try app.accepted()
        try app.makeResume(job)
        func save(_ text: String) async throws {
            try await app.prepare(job, answers: [.init(question: "Links?", answer: text, source: .written)])
        }
        await expectRefused("me/secret, me/down:") {
            try await save("https://github.com/me/open, https://github.com/me/secret, and github.com/me/down.")
        }
        try await save("https://github.com/me/open.git, my profile https://github.com/me, and Secret, which is private")
    }
}
