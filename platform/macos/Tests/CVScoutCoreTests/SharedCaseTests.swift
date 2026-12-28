import Foundation
import Testing

@testable import CVScoutCore

/// The cases in shared/cases, which every version of CV Scout has to pass.
struct SharedCaseTests {
    private func read<Cases: Decodable>(_ name: String, as type: Cases.Type) throws -> Cases {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: Data(contentsOf: cases.appending(path: name)))
    }

    @Test func addresses() throws {
        struct Cases: Decodable {
            struct Clean: Decodable { let given: String, cleaned: String? }
            struct Name: Decodable { let url: String, name: String }
            struct Kind: Decodable { let url: String, kind: SourceKind }
            let clean: [Clean], name: [Name], kind: [Kind]
        }
        let cases = try read("addresses.json", as: Cases.self)
        for item in cases.clean { #expect((try? WebAddress.clean(item.given)) == item.cleaned, "\(item.given)") }
        for item in cases.name { #expect(WebAddress.name(from: item.url) == item.name) }
        for item in cases.kind { #expect(WebAddress.kind(of: item.url) == item.kind) }
    }

    @Test func sites() throws {
        struct Cases: Decodable {
            struct Item: Decodable { let url: String, site: String? }
            let cases: [Item]
        }
        for item in try read("sites.json", as: Cases.self).cases { #expect(AccountSite.of(item.url) == item.site, "\(item.url)") }
    }

    @Test func fingerprints() throws {
        struct Cases: Decodable {
            struct Item: Decodable { let company: String, title: String, location: String?, fingerprint: String }
            let fingerprint: [Item]
        }
        for item in try read("fingerprints.json", as: Cases.self).fingerprint {
            #expect(Fingerprint.of(company: item.company, title: item.title, location: item.location) == item.fingerprint)
        }
    }

    @Test func stages() throws {
        struct Cases: Decodable {
            struct Item: Decodable { let stage: Stage, outcome: Outcome, newStage: Stage?, newOutcome: Outcome?, result: [String]? }
            let change: [Item]
        }
        for item in try read("stages.json", as: Cases.self).change {
            let result = try? Store.nextState(item.stage, item.outcome, stage: item.newStage, outcome: item.newOutcome)
            #expect(result.map { [$0.0.rawValue, $0.1.rawValue] } == item.result, "\(item)")
        }
    }

    @Test func repositories() throws {
        struct Cases: Decodable {
            struct Item: Decodable { let text: String, repositories: [String] }
            let found: [Item]
        }
        for item in try read("repositories.json", as: Cases.self).found {
            #expect(LinkChecker.repositories(in: item.text) == item.repositories)
        }
    }

    @Test func blockers() async throws {
        struct Cases: Decodable {
            struct Item: Decodable { let blocker: String, kind: Attention }
            let kind: [Item]
        }
        let app = try Installation()
        let job = try app.accepted()
        try app.makeResume(job)
        for item in try read("blockers.json", as: Cases.self).kind {
            let draft = try await app.store.saveDraft(job: job, formURL: "https://a.com", answers: [], blocker: item.blocker)
            #expect(draft.attention == item.kind, "\(item.blocker)")
        }
    }

    @Test func screenings() throws {
        struct Cases: Decodable {
            struct Item: Decodable { let verdicts: [Verdict?], overruled: Bool, progress: JobProgress, stage: JobStage }
            let progress: [Item]
        }
        for item in try read("screenings.json", as: Cases.self).progress {
            let app = try Installation()
            let job = try app.accepted()
            for verdict in item.verdicts { try app.makeResume(job, verdict) }
            if item.overruled { try app.store.overruleScreening(job: job, resume: #require(try app.store.resume(forJob: job)).id) }
            #expect(try app.progress(job) == item.progress && app.store.jobsPerStage() == [item.stage: 1], "\(item)")
        }
    }
}
