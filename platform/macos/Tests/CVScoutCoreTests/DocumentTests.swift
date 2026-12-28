import Foundation
import Testing

@testable import CVScoutCore

struct DocumentTests {
    let app: Installation
    var store: Store { app.store }

    init() throws { app = try Installation() }

    @Test func changingOnePassageAndGoingBack() async throws {
        let first = try store.versions(of: .experience)[0].version
        try store.editDocument(.experience, replacing: "20 patients", with: "25 patients", note: "Corrected the number")
        #expect(try store.document(.experience).contains("25 patients"))
        #expect(try store.versions(of: .experience).map(\.note) == ["Corrected the number", ""])
        #expect(try store.document(named: "experience", version: first).contains("20 patients"))
        // The passage is gone now, and one that's there more than once is unclear.
        for (old, problem) in [("20 patients", "isn't in the document"), ("|", "times"), ("", "isn't in")] {
            await expectRefused(problem) { try store.editDocument(.experience, replacing: old, with: "x") }
        }
    }

    @Test func anExperienceTheResumeMakerCannotReadIsRefused() async throws {
        for (text, problem) in [
            (experience.replacing("## Skills", with: "## Talents"), "no \"## Skills\" section"), (experience.replacing("| Phone |", with: "| Mobile |"), "Phone"),
            ("", "empty"), (String(repeating: "x", count: 200_001), "200,000"),
        ] { await expectRefused(problem) { try store.saveDocument(.experience, text: text) } }
        #expect(try store.document(.experience) == experience)
    }

    @Test func aNewInstallationSaysWhatIsMissing() async throws {
        let store = try Installation(isSetUp: false)
        #expect(try store.store.missingDocuments() == PersonalDocument.allCases)
        #expect(try !store.store.documentNames().contains("experience"))
        await expectRefused("set-up") { _ = try store.store.document(.experience) }
        let profile = try store.store.profile()
        #expect(profile.preferredPlaces.isEmpty && profile.industries.isEmpty && profile.jobTitles.isEmpty && profile.payMin == 50_000)
    }

    @Test func sharedDocumentsAndInstructions() async throws {
        #expect(try store.document(named: "job-fit").contains("long shot"))
        await expectRefused("There are: ") { _ = try store.document(named: "../README") }
        await expectRefused("versions") { _ = try store.document(named: "job-fit", version: 1) }
        #expect(ExperienceLayout.problems(try store.document(named: "experience-template")) == [])
        #expect(try store.instructions().map(\.name) == ["set-up", "find-jobs", "rate-jobs", "make-resumes", "screen-resumes", "prepare-applications", "submit-applications", "check-email"])
        for name in ["/rate-jobs", "/cv-rate-jobs"] { #expect(try store.instructions(named: name).text.contains("list_jobs_needing")) }
        #expect(try store.instructions().allSatisfy { !$0.description.isEmpty })
    }

    @Test func theProfileIsTidiedAndChecked() async throws {
        let saved = try store.changeProfile {
            $0.payMin = 120_000
            $0.preferredPlaces = [" Boise,  ID ", "", "boise, id", "Reno, NV"]
            $0.jobTitles = [" Dental  Hygienist", ""]
        }
        #expect(saved.payMin == 120_000 && saved.preferredPlaces == ["Boise, ID", "Reno, NV"] && saved.jobTitles == ["Dental Hygienist"])
        let bad: [@Sendable (inout Profile) -> Void] = [
            { $0.payMax = 1 }, { $0.yearsMin = 11 }, { $0.workplaces = [] }, { ($0.preferredPlaces, $0.anywhereInUs) = ([], false) }, { $0.payMin = -1 },
            { $0.jobTitles = [String(repeating: "x", count: 101)] },
        ]
        for change in bad { await expectRefused { try store.changeProfile(change) } }
        #expect(try store.profile() == saved)
    }
}
