import Foundation
import Testing

@testable import CVScoutCore

struct ScreeningTests {
    let app: Installation
    var store: Store { app.store }

    init() throws { app = try Installation() }

    @Test func onlyAResumeThatPassedGetsAnApplication() async throws {
        let job = try app.accepted()
        try app.makeResume(job, nil)
        #expect(try app.needing(.screen) == [job] && app.needing(.prepare) == [])
        await expectRefused("screened first") { try await app.prepare(job) }
        try app.screen(job, .improve)
        #expect(try app.needing(.screen) == [] && app.needing(.prepare) == [] && app.needing(.resume) == [job])
        await expectRefused("didn't pass") { try await app.prepare(job) }
        try app.makeResume(job)
        #expect(try app.needing(.prepare) == [job] && app.needing(.resume) == [])
        try await app.prepare(job)
    }

    @Test func theWriterHearsWhyUntilAVersionPasses() throws {
        let job = try app.accepted()
        func screening() throws -> Screening? { try store.jobsNeeding(.resume).items.first?.screening }
        #expect(try screening() == nil)
        try app.makeResume(job, .improve)
        #expect(try screening()?.changes == ["Show Go"])
        // A version that fails its checks isn't screened, so what was wrong before still counts.
        try store.saveResume(job: job, content: "{}")
        try store.finishResume(store.resumesToMake().items[0].id, .problems(["Too long"]))
        #expect(try app.progress(job) == .resumeProblem && screening()?.reasons == ["Because"])
        try app.makeResume(job, .interview)
        try store.sendBackResume(job: job, feedback: "Shorter")
        #expect(try app.needing(.resume) == [job] && screening() == nil)
    }

    @Test func anAgentStopsAfterTwoRewritesAndTheUserDecides() async throws {
        let job = try app.accepted()
        for _ in 1...3 {
            #expect(try app.needing(.resume) == [job])
            try app.makeResume(job, .improve)
        }
        #expect(try app.needing(.resume) == [] && app.progress(job) == .decideResume)
        let resume = try #require(try store.resume(forJob: job)).id
        await expectRefused("has changed") { try store.overruleScreening(job: job, resume: resume - 1) }
        try store.overruleScreening(job: job, resume: resume)
        #expect(try app.needing(.prepare) == [job])
        // An agent that was still at it doesn't replace what the user chose. The user can.
        await expectRefused("as it is") { try store.saveResume(job: job, content: "{}") }
        await expectRefused("has changed") { try store.overruleScreening(job: job, resume: resume) }
        try store.sendBackResume(job: job, feedback: "Mention Go")
        #expect(try app.needing(.resume) == [job])
        try store.saveResume(job: job, content: "{}")
    }

    @Test func aVerdictIsAboutTheVersionThatWasRead() async throws {
        let job = try app.accepted()
        try app.makeResume(job, nil)
        let old = try store.resumeToScreen(job: job).resume.id
        try app.makeResume(job, nil)
        await expectRefused("has changed") { try store.saveScreening(job: job, resume: old, .interview, reasons: ["Good"]) }
        try app.screen(job, .interview)
        await expectRefused("no resume that waits") { try app.screen(job, .improve) }
    }

    @Test func aVerdictNeedsItsReasons() async throws {
        let job = try app.accepted()
        try app.makeResume(job, nil)
        let resume = try store.resumeToScreen(job: job).resume.id
        func save(_ verdict: Verdict, _ reasons: [String], _ requirements: [Requirement] = []) throws {
            try store.saveScreening(job: job, resume: resume, verdict, reasons: reasons, requirements: requirements)
        }
        await expectRefused("reasons") { try save(.interview, [" "]) }
        await expectRefused("changes") { try save(.improve, ["Weak"]) }
        await expectRefused("is required") { try save(.unqualified, ["Weak"], [Requirement("Go", required: false, shown: .no)]) }
        await expectRefused("Quote") { try save(.interview, ["Good"], [Requirement("Go", shown: .yes)]) }
        #expect(try app.needing(.screen) == [job])
    }

    @Test func anApplicationThatWasPreparedBeforeGoesOn() async throws {
        let job = try app.accepted()
        try app.makeResume(job)
        try await app.prepare(job)
        try app.sql("DELETE FROM resume_screenings")
        #expect(try app.progress(job) == .toApprove && app.needing(.screen) == [])
        try store.discardDraft(job: job)
        #expect(try app.needing(.screen) == [job])
    }
}
