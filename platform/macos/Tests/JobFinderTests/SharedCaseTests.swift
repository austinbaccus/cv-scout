import Foundation
import Testing

@testable import CVScoutCore
@testable import JobFinder

private let cases = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../shared/cases").standardizedFileURL

private func read(_ name: String) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: Data(contentsOf: cases.appending(path: name))) as! [String: Any]
}

/// The cases in shared/cases, which every version of CV Scout has to pass.
struct SharedCaseTests {
    private func filter(_ settings: [String: Any]) -> Filter {
        Filter(
            Profile(
                payMin: settings["pay_min"] as! Int, payMax: 10_000_000, desiredSalary: 0, yearsMin: 0, yearsMax: 60,
                workplaces: (settings["workplaces"] as! [String]).map { Workplace(rawValue: $0)! },
                preferRemote: settings["prefer_remote"] as! Bool, preferredPlaces: settings["preferred_places"] as! [String],
                anywhereInUs: settings["anywhere_in_us"] as! Bool, notes: "", jobTitles: settings["job_titles"] as! [String],
                industries: settings["industries"] as! [String], findCompanies: true))
    }

    @Test func judgments() throws {
        let all = try read("filter.json")
        for item in all["judged"] as! [[String: Any]] {
            let settings = (all["settings"] as! [String: Any]).merging(item["settings"] as? [String: Any] ?? [:]) { $1 }
            let posting = Posting(
                url: "", title: item["title"] as! String, location: item["location"] as? String,
                workplace: (item["workplace"] as? String).flatMap(Workplace.init(rawValue:)), payMax: item["pay_max"] as? Int,
                description: item["description"] as? String)
            let judged = filter(settings).judged(posting, industry: item["industry"] as? String)
            #expect(judged.rejection == item["rejection"] as? String, "\(item)")
            #expect(judged.preferred == item["preferred"] as? Bool, "\(item)")
            #expect(judged.score == item["score"] as? Int, "\(item)")
        }
    }

    @Test func textOfPages() throws {
        for item in try read("postings.json")["text"] as! [[String: Any]] {
            #expect(HTML.text(item["html"] as! String) == item["text"] as? String, "\(item)")
        }
    }

    @Test func payInTexts() throws {
        for item in try read("postings.json")["pay"] as! [[String: Any]] {
            #expect(Pay(in: item["text"] as! String).map { [$0.low, $0.high] } == item["range"] as? [Int], "\(item)")
        }
    }

    @Test func boardsBehindAddresses() throws {
        for item in try read("postings.json")["board"] as! [[String: Any]] {
            #expect(Feeds.board(in: item["text"] as! String).map { [$0.feed, $0.board] } == item["board"] as? [String], "\(item)")
        }
    }
}
