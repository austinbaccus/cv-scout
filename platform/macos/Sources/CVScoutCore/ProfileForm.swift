import Foundation

/// The profile while the user types in it. Numbers and lists are the text as typed, so an empty field or a new line stays as it is.
public struct ProfileForm: Equatable, Sendable {
    public var payMin, payMax, desiredSalary, yearsMin, yearsMax: String
    /// One per line.
    public var jobTitles, industries: String
    public var workplaces: Set<Workplace>
    public var preferRemote, anywhereInUs, findCompanies: Bool
    public private(set) var places: [String]
    /// Typed, but not added yet.
    public var newPlace = ""
    public var notes: String

    public init(_ profile: Profile) {
        (payMin, payMax, desiredSalary) = (String(profile.payMin), String(profile.payMax), String(profile.desiredSalary))
        (yearsMin, yearsMax) = (String(profile.yearsMin), String(profile.yearsMax))
        (jobTitles, industries) = (profile.jobTitles.joined(separator: "\n"), profile.industries.joined(separator: "\n"))
        (workplaces, places, notes) = (Set(profile.workplaces), profile.preferredPlaces, profile.notes)
        (preferRemote, anywhereInUs, findCompanies) = (profile.preferRemote, profile.anywhereInUs, profile.findCompanies)
    }

    public mutating func addPlace() {
        let name = newPlace.trimmed
        if !name.isEmpty, !places.contains(where: { $0.lowercased() == name.lowercased() }) { places.append(name) }
        newPlace = ""
    }

    public mutating func removePlace(_ name: String) { places.removeAll { $0 == name } }

    public func profile() throws -> Profile {
        func number(_ text: String, _ name: String) throws -> Int {
            // People also write "$120,000".
            guard let number = Int(text.filter { !"$, ".contains($0) }) else { throw Problem.invalid("\(name) has to be a whole number") }
            return number
        }
        func lines(_ text: String) -> [String] { text.components(separatedBy: "\n").map(\.trimmed).filter { !$0.isEmpty } }
        // A place that was typed but not added yet counts too.
        var form = self
        form.addPlace()
        return Profile(
            payMin: try number(payMin, "The lowest pay"), payMax: try number(payMax, "The highest pay"),
            desiredSalary: try number(desiredSalary, "The desired salary"), yearsMin: try number(yearsMin, "The fewest years"),
            yearsMax: try number(yearsMax, "The most years"), workplaces: Workplace.allCases.filter(workplaces.contains), preferRemote: preferRemote,
            preferredPlaces: form.places, anywhereInUs: anywhereInUs, notes: notes, jobTitles: lines(jobTitles), industries: lines(industries),
            findCompanies: findCompanies)
    }
}
