import CVScoutCore
import Foundation

extension Stage {
    var name: String {
        switch self {
        case .applied: "Applied"
        case .phoneScreen: "Phone screen"
        case .round1: "Round 1"
        case .round2: "Round 2"
        case .round3: "Round 3"
        case .round4: "Round 4"
        case .round5: "Round 5"
        case .final: "Final round"
        }
    }
}

extension Outcome {
    var name: String {
        switch self {
        case .noResponse: "No response"
        case .interviewing: "Interviewing"
        case .noInterview: "No interview"
        case .noOffer: "No offer"
        case .offer: "Offer"
        case .withdrawn: "Withdrawn"
        }
    }
}

/// Such as "1 job" or "2,000 jobs".
func count(_ n: Int, _ thing: String) -> String { "\(n.formatted()) \(thing)\(n == 1 ? "" : "s")" }

func fileSize(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file)) }
