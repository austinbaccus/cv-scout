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

func fileSize(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }

let fitNames = ["0 · Not rated yet", "1 · Long shot", "2 · Hard", "3 · Fair chance", "4 · Likely", "5 · Easy"]

/// Such as "Dec 25", with the year when it's another one.
func day(_ date: Date) -> String {
    let isThisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
    return date.formatted(isThisYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
}

/// Such as "3 h ago", short enough for a column.
func ago(_ date: Date) -> String {
    let minutes = Int(Date.now.timeIntervalSince(date) / 60)
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes) min ago" }
    if minutes < 60 * 24 { return "\(minutes / 60) h ago" }
    let days = minutes / (60 * 24)
    return days < 31 ? "\(days) d ago" : day(date)
}
