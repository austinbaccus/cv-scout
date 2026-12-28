import Foundation
import Synchronization
import Testing

@testable import CVScoutCore
@testable import JobFinder

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A pretend web that remembers what it was asked.
final class PretendWeb: Sendable {
    private let asked = Mutex<[String]>([])
    private let answer: @Sendable (URLRequest) throws -> Web.Answer

    init(_ answer: @escaping @Sendable (URLRequest) throws -> Web.Answer) { self.answer = answer }

    var web: Web {
        Web { request in
            self.asked.withLock { $0.append(request.url!.absoluteString) }
            return try self.answer(request)
        }
    }
    var requests: [String] { asked.withLock { $0 } }
}

func json(_ value: Any, status: Int = 200) -> Web.Answer {
    Web.Answer(status: status, body: try! JSONSerialization.data(withJSONObject: value))
}

/// Time that only passes when someone sleeps.
final class PretendClock: Sendable {
    private let time = Mutex(100.0)
    let onSleep = Mutex<(@Sendable () async -> Void)?>(nil)
    var seconds: Double { time.withLock { $0 } }
    var clock: Clock {
        Clock(
            now: { self.seconds },
            sleep: { seconds in
                try Task.checkCancellation()
                self.time.withLock { $0 += seconds }
                let once = self.onSleep.withLock { action in
                    defer { action = nil }
                    return action
                }
                await once?()
                await Task.yield()
            })
    }
}

let filter = Filter(profile())

func profile(findCompanies: Bool = true, industries: [String] = []) -> Profile {
    Profile(
        payMin: 100_000, payMax: 200_000, desiredSalary: 150_000, yearsMin: 0, yearsMax: 10, workplaces: [.remote, .hybrid, .onsite],
        preferRemote: true, preferredPlaces: ["Seattle, WA"], anywhereInUs: true, notes: "", jobTitles: [], industries: industries,
        findCompanies: findCompanies)
}

func expectProblem(_ words: String, sourceLocation: SourceLocation = #_sourceLocation, _ work: () async throws -> Void) async {
    do {
        try await work()
        Issue.record("This should have failed", sourceLocation: sourceLocation)
    } catch {
        #expect((error as? SiteProblem)?.localizedDescription.contains(words) == true, "\(error)", sourceLocation: sourceLocation)
    }
}
