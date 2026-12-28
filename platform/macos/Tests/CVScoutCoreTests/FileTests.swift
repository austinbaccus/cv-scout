import Foundation
import GRDB
import Testing
import ZIPFoundation

@testable import CVScoutCore

struct FileTests {
    let app: Installation
    var store: Store { app.store }
    private let portable = cases.appending(path: "portable.cvscout")

    init() throws { app = try Installation(isSetUp: false) }

    /// The same file with one entry changed. nil takes the entry out.
    private func changed(_ file: URL, _ name: String, _ change: (Data) throws -> Data?) throws -> URL {
        let copy = app.folder.appending(path: "\(UUID().uuidString).cvscout")
        let old = try Archive(url: file, accessMode: .read), new = try Archive(url: copy, accessMode: .create)
        for entry in old {
            var data = Data()
            _ = try old.extract(entry) { data += $0 }
            guard let data = entry.path == name ? try change(data) : data else { continue }
            try new.addEntry(with: entry.path, type: .file, uncompressedSize: Int64(data.count)) { data.subdata(in: Int($0)..<Int($0) + $1) }
        }
        return copy
    }

    private func about(_ change: @escaping (inout [String: Any]) -> Void) -> (Data) throws -> Data? {
        { data in
            var about = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            change(&about)
            return try JSONSerialization.data(withJSONObject: about)
        }
    }

    // MARK: Everything

    @Test func aFileFromThePortableVersionBringsEverythingOver() throws {
        let inside = try store.lookInside(portable)
        #expect(inside.jobs == 4 && inside.applications == 1 && inside.sources == 1 && inside.resumes == 1)
        try store.importEverything(from: portable)

        let job = try store.job(app.id(1))
        #expect(job.description == "Tab\there\nand \\backslash\\ and 日本" && job.payMin == 100_000 && job.workplace == .remote && job.preferred)
        #expect(job.postedAt.map(PostgresText.text) == "2026-12-01 10:20:30.123456+00" && job.fit == 4 && job.fitBy == .agent && job.rank == 1)
        #expect(job.decidedBy == .user && job.sourceName == "Acme")
        // An approval doesn't travel.
        let draft = try store.draft(forJob: job.id)
        #expect(job.progress == .toApprove && draft.approvedAt == nil)
        #expect(draft.answers.map(\.answer) == ["Yes", "None"] && draft.answers.last?.source == .user)
        #expect(try Data(contentsOf: store.resumeFile(#require(draft.resume))) == Data("%PDF-1.7 example".utf8))
        #expect(try #require(try store.resume(forJob: job.id)).content.contains(#"A\n\"B\""#))
        let application = try #require(try store.applications().first)
        #expect(application.stage == .phoneScreen && application.events.map(\.stage) == [.applied, .phoneScreen] && application.notes == "Called")
        let profile = try store.profile()
        #expect(profile.jobTitles == ["Nurse", #"Käse, "quoted" \ slash"#] && profile.preferredPlaces == ["Reno, NV"])
        #expect(profile.notes == "Line one\nLine\ttwo \\N" && profile.workplaces == [.remote, .hybrid] && profile.industries == ["space"])
        #expect(try store.versions(of: .experience).map(\.note) == ["Corrected", "First version"])
        #expect(try store.savedAnswers().map(\.answer) == ["None"])
        #expect(try store.candidateTotals().known == 2 && store.sources()[0].lastError == "Down")
        // Saved jobs are recognized, and new ones get numbers that aren't taken.
        let twin = Posting(url: "https://other.com/x", title: "Software Engineer 2", company: "ACME, Inc.", location: "Seattle, WA")
        #expect(try store.savePostings([twin]).duplicates == 1)
        #expect(try store.addJob(url: "https://x.com/77", title: "New", company: "X").id > 4)
    }

    @Test func everythingSurvivesGoingOutAndIn() throws {
        try store.importEverything(from: portable)
        try app.sql(
            """
            INSERT INTO resume_screenings (resume_id, verdict, reasons, changes, requirements, overruled_at, created_at)
              SELECT id, 'improve', '["No \\"Go\\", or {any}"]', '["Show it"]', '[{"requirement":"Go","required":true,"shown":"no"}]', 5, 4 FROM resumes
            """)
        try app.sql("UPDATE drafts SET state = 'needs_user', blocker = 'A login', blocker_kind = 'other'")
        let before = try app.contents()
        #expect(before["resume_screenings"]?.count == 1)
        let file = app.folder.appending(path: "out.cvscout")
        try store.exportEverything(to: file)
        // The portable version's tests import this one.
        if ProcessInfo.processInfo.environment["UPDATE_CASES"] != nil {
            try Data(contentsOf: file).write(to: cases.appending(path: "mac.cvscout"))
        }
        let other = try Installation()
        try other.store.importEverything(from: file)
        #expect(try other.contents() == before)
        #expect(other.store.resumeFiles().map(\.name) == store.resumeFiles().map(\.name))
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.store.folders.resumes.path).count == 1)
    }

    @Test func aFileFromBeforeTheNewNameStillWorks() throws {
        var file = try changed(portable, "about.json", about { ($0["format"], $0["migrations"]) = ("career-blops-data", Array(($0["migrations"] as! [String]).prefix(12))) })
        file = try changed(file, "tables/jobs") { Data(String(decoding: $0, as: UTF8.self).replacing("\tuser\t", with: "\tsomebody\t").utf8) }
        file = try changed(file, "tables/drafts") { Data(String(decoding: $0, as: UTF8.self).replacing("\"user\"", with: "\"somebody\"").utf8) }
        try store.importEverything(from: file)
        #expect(try store.job(app.id(1)).decidedBy == .user)
        #expect(try store.draft(forJob: app.id(1)).answers.last?.source == .user)
    }

    @Test func aBlockerFromAnOlderFileGetsItsKind() throws {
        let file = try changed(portable, "tables/drafts") {
            Data(String(decoding: $0, as: UTF8.self).replacing("\\N\tapproved", with: "Asks for an account\tneeds_user").utf8)
        }
        try store.importEverything(from: file)
        #expect(try store.draft(forJob: app.id(1)).blockerKind == .accountNeeded)
    }

    @Test func aBadFileChangesNothing() async throws {
        try store.importEverything(from: portable)
        let resume = try store.resumeFile(store.resumeFiles()[0].name)
        try Data("%PDF newer".utf8).write(to: resume)
        let before = try app.contents()
        let bad: [(String, (Data) throws -> Data?, String)] = [
            ("about.json", about { $0["format"] = "other" }, "isn't a file"), ("about.json", { _ in nil }, "isn't a file"),
            ("about.json", about { $0["version"] = 2 }, "newer version"), ("about.json", about { $0["migrations"] = ["9999_later.sql"] }, "newer version"),
            ("about.json", about { $0["migrations"] = ["0002_separate_finder.sql"] }, "damaged"), ("about.json", about { $0["tables"] = [:] }, "damaged"),
            ("tables/jobs", { _ in nil }, "damaged"), ("tables/jobs", { $0.prefix(40) }, "damaged"), ("tables/jobs", { _ in Data() }, "damaged"),
            ("tables/profile", { _ in Data() }, "damaged"),
            ("tables/candidate_searches", { _ in Data("soon\n".utf8) }, "damaged"),
        ]
        for (name, change, problem) in bad {
            let file = try changed(portable, name, change)
            await expectRefused(problem) { try store.importEverything(from: file) }
            #expect(try app.contents() == before)
        }
        #expect(try Data(contentsOf: resume) == Data("%PDF newer".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.folders.resumes.path).count == 1)
        let hello = app.folder.appending(path: "hello")
        try Data("hello".utf8).write(to: hello)
        await expectRefused("isn't a file") { try store.importEverything(from: hello) }
        await expectRefused("isn't a file") { _ = try store.lookInside(hello) }
    }

    @Test func aResumeCannotBeWrittenElsewhere() async throws {
        let file = try changed(portable, "", { $0 })
        let archive = try Archive(url: file, accessMode: .update)
        try archive.addEntry(with: "resumes/../../evil.pdf", type: .file, uncompressedSize: Int64(1)) { (_: Int64, _: Int) in Data("x".utf8) }
        await expectRefused("isn't allowed") { try store.importEverything(from: file) }
        #expect(!FileManager.default.fileExists(atPath: app.folder.appending(path: "../evil.pdf").path))
        #expect(!FileManager.default.fileExists(atPath: app.folder.appending(path: "evil.pdf").path))
        #expect(try store.jobs(JobQuery(.all)).total == 0)
    }

    @Test func workFromBeforeAnImportIsRefused() async throws {
        try store.importEverything(from: portable)
        let source = try store.sources()[0].id
        let old = store.dataID
        try store.importEverything(from: portable)
        await expectRefused("Other data") { try store.savePostings([], source: source, complete: true, from: old) }
        await expectRefused("Other data") { try store.finishCheck(source, from: old) }
        try store.savePostings([], source: source, complete: true, from: store.dataID)
    }

    @Test func aNewInstallationCanBeExportedToo() throws {
        let file = app.folder.appending(path: "out.cvscout")
        try store.exportEverything(to: file)
        try store.importEverything(from: file)
        #expect(try store.missingDocuments() == PersonalDocument.allCases)
    }

    @Test func timesFromEverywhere() {
        for (text, same) in [
            ("2026-12-25 04:52:00.5+05:30", "2026-12-24 23:22:00.500000+00"), ("2026-12-25T04:52:00Z", "2026-12-25 04:52:00+00"),
            ("1969-12-31 23:59:59.999999+00", "1969-12-31 23:59:59.999999+00"), ("2024-02-29 00:00:00-08", "2024-02-29 08:00:00+00"),
        ] { #expect(PostgresText.time(text).map(PostgresText.text) == same) }
        #expect(PostgresText.time("tomorrow") == nil)
    }

    // MARK: The profile

    private func profileFile(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> ProfileFile {
        var file = try JSONSerialization.jsonObject(with: Data(contentsOf: cases.appending(path: "portable-profile.json"))) as! [String: Any]
        change(&file)
        return try ProfileFile(reading: JSONSerialization.data(withJSONObject: file))
    }

    @Test func aProfileMovesToANewInstallation() throws {
        for _ in 1...2 { try store.importProfile(profileFile { $0["format"] = "career-blops-profile" }) }
        #expect(try store.document(.experience).contains("25 patients") && store.versions(of: .experience).count == 1)
        #expect(try store.profile().jobTitles == ["Nurse", #"Käse, "quoted" \ slash"#])
        // An agent has to see which company an answer was for, although that job isn't here.
        #expect(try store.savedAnswers().map(\.company) == ["Acme"])

        let other = try Installation(isSetUp: false)
        try other.store.importProfile(ProfileFile(reading: store.exportProfile()))
        #expect(try other.store.savedAnswers() == store.savedAnswers() && other.store.profile() == store.profile())
    }

    @Test func onlyTheChosenPartsAreImported() throws {
        try store.importProfile(profileFile(), parts: [.experience])
        #expect(try store.missingDocuments() == [.applicationAnswers, .relevantJobs] && store.savedAnswers().isEmpty)
        #expect(try store.profile().jobTitles.isEmpty)
    }

    @Test func anOlderFileKeepsTheSettingsItDoesNotHave() throws {
        try store.changeProfile { $0.notes = "No nights" }
        try store.importProfile(
            profileFile { file in
                var preferences = file["job_preferences"] as! [String: Any]
                var settings = preferences["settings"] as! [String: Any]
                settings["notes"] = nil
                preferences["settings"] = settings
                file["job_preferences"] = preferences
            })
        #expect(try store.profile().notes == "No nights" && store.profile().industries == ["space"])
    }

    @Test func aBadProfileChangesNothing() async throws {
        let before = try app.contents()
        let bad: [((inout [String: Any]) -> Void, String)] = [
            ({ $0["format"] = "other" }, "isn't a profile"), ({ $0["version"] = 2 }, "newer version"), ({ $0["form_answers"] = nil }, "form answers"),
            ({ $0["experience"] = "# Me" }, "no \"## Contact\" section"), ({ $0["experience"] = experience + "\0x" }, "characters"),
            ({ $0["experience"] = 5 }, "mistake in experience"),
            ({ $0["job_preferences"] = ["document": "x", "settings": ["pay_min": "lots"]] }, "mistake in jobPreferences → settings → payMin"),
            ({ $0["job_preferences"] = ["document": "x", "settings": ["pay_min": 900_000]] }, "highest pay"),
            ({ $0["job_preferences"] = ["document": " "] }, "empty"),
        ]
        for (change, problem) in bad { await expectRefused(problem) { try store.importProfile(profileFile(change)) } }
        #expect(try app.contents() == before)
    }

    // MARK: Clearing old files

    private func close(_ job: Int64, daysAgo: Double) throws {
        try app.sql("UPDATE jobs SET closed_at = ?, description = 'Text' WHERE id = ?", [Date.now.addingTimeInterval(-daysAgo * day).micros, job])
    }

    private func resume(_ job: Int64) throws -> String { try #require(try store.resume(forJob: job)?.file) }
    private func exists(_ file: String) -> Bool { (try? store.resumeFile(file)) != nil }
    private let nothing = Cleared(resumes: 0, resumesBytes: 0, descriptions: 0)

    @Test func aReplacedResumeIsClearedAndTheNewestStays() throws {
        let job = try app.accepted()
        try app.makeResume(job)
        let old = try resume(job)
        // A new version that isn't finished doesn't replace anything yet.
        try store.sendBackResume(job: job, feedback: "Shorter")
        #expect(try store.storageUse().oldResumes == 0)
        try app.makeResume(job)
        #expect(try store.storageUse().oldResumes == 1 && store.storageUse().oldResumesBytes == pdf.count)
        #expect(try store.clearOldFiles().resumes == 1)
        #expect(try !exists(old) && exists(resume(job)) && store.resumeFiles().count == 1)
        #expect(try store.clearOldFiles() == nothing)
    }

    @Test func jobsThatAreOverLoseTheirFilesButStayKnown() throws {
        let jobs = try (1...3).map { try app.accepted($0) }
        for job in jobs { try app.makeResume(job) }
        let files = try jobs.map(resume)
        try close(jobs[0], daysAgo: 31)
        try close(jobs[1], daysAgo: 29)
        let cleared = try store.clearOldFiles()
        #expect(cleared.resumes == 1 && cleared.descriptions == 1 && files.map(exists) == [false, true, true])
        #expect(try store.job(jobs[0]).description == nil && store.job(jobs[1]).description == "Text")
        #expect(try store.knownURLs([posting(1).url]).count == 1)
    }

    @Test func whatWasSentIsKept() async throws {
        let sent = try app.accepted()
        try app.makeResume(sent)
        let file = try resume(sent)
        try app.makeResume(sent)
        try store.addApplication(job: sent, resume: file)
        try close(sent, daysAgo: 400)
        try app.store.saveDocument(.experience, text: experience)
        let unsure = try await app.approved(2)
        _ = try store.startSubmission(job: unsure)
        try close(unsure, daysAgo: 400)
        // A newer resume replaced the sent one, but the sent one is part of the application.
        #expect(try store.clearOldFiles() == nothing)
        #expect(exists(file))
    }

    @Test func otherFilesInTheFolderAreLeftAlone() throws {
        let job = try app.accepted()
        try app.makeResume(job)
        let folder = try store.resumeFile(resume(job)).deletingLastPathComponent()
        try Data("Mine".utf8).write(to: folder.appending(path: "notes.txt"))
        try close(job, daysAgo: 31)
        #expect(try store.clearOldFiles().resumes == 1)
        #expect(store.resumeFiles().map { ($0.name as NSString).lastPathComponent } == ["notes.txt"])
    }
}
