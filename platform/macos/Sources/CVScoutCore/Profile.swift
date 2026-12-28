import Foundation
import GRDB

/// What the user is looking for.
public struct Profile: StoredRow, Codable, Equatable {
    public var payMin: Int
    public var payMax: Int
    public var desiredSalary: Int
    public var yearsMin: Int
    public var yearsMax: Int
    public var workplaces: [Workplace]
    public var preferRemote: Bool
    public var preferredPlaces: [String]
    public var anywhereInUs: Bool
    public var notes: String
    /// Titles the finder looks for. Empty means its own rules for software and AI engineering.
    public var jobTitles: [String]
    /// Companies in these industries are checked first and always added, and their jobs come a little earlier.
    public var industries: [String]
    /// Whether the finder may add companies by itself.
    public var findCompanies: Bool

    /// The settings the finder filters with. After a change to one, its sites have to be read again.
    private var finderSettings: [AnyHashable] {
        [jobTitles, industries, payMin, workplaces, preferRemote, preferredPlaces, anywhereInUs]
    }

    /// Tidied up, or refused when it contradicts itself.
    fileprivate func checked() throws -> Profile {
        func within(_ value: Int, _ most: Int, _ name: String) throws {
            if !(0...most).contains(value) { throw Problem.invalid("\(name) has to be from 0 to \(most)") }
        }
        try within(payMin, 10_000_000, "The lowest pay")
        try within(payMax, 10_000_000, "The highest pay")
        try within(desiredSalary, 10_000_000, "The desired salary")
        try within(yearsMin, 60, "The fewest years")
        try within(yearsMax, 60, "The most years")
        if payMax < payMin { throw Problem.invalid("The highest pay can't be below the lowest") }
        if yearsMax < yearsMin { throw Problem.invalid("The most years can't be below the fewest") }
        if workplaces.isEmpty { throw Problem.invalid("Choose at least one of remote, hybrid and on-site") }
        if notes.count > 5000 { throw Problem.invalid("The notes can have at most 5000 characters") }
        var profile = self
        profile.workplaces = Workplace.allCases.filter(workplaces.contains)
        profile.jobTitles = try Self.tidied(jobTitles, most: 100, longest: 100, "job titles")
        profile.preferredPlaces = try Self.tidied(preferredPlaces, most: 100, longest: 100, "places")
        profile.industries = try Self.tidied(industries.map { $0.lowercased() }, most: 50, longest: 60, "industries").sorted()
        if profile.preferredPlaces.isEmpty, !anywhereInUs {
            throw Problem.invalid("Add a preferred place, or accept jobs anywhere in the US")
        }
        return profile
    }

    /// Without empty ones, and with each only once.
    private static func tidied(_ names: [String], most: Int, longest: Int, _ what: String) throws -> [String] {
        var seen: Set<String> = []
        let names = names.map(\.singleSpaced).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        if names.count > most { throw Problem.invalid("There can be at most \(most) \(what)") }
        if let name = names.first(where: { $0.count > longest }) { throw Problem.invalid("This is too long: \(name.prefix(40))…") }
        return names
    }

    fileprivate func needsNewReading(after old: Profile) -> Bool { finderSettings != old.finderSettings }
}

extension Store {
    public func profile() throws -> Profile { try database.read(profile) }

    public func profile(_ db: Database) throws -> Profile { try Profile.fetchOne(db, sql: "SELECT * FROM profile")! }

    @discardableResult
    public func saveProfile(_ profile: Profile) throws -> Profile {
        try database.write { db in
            try self.saveProfile(db, profile)
            return try self.profile(db)
        }
    }

    /// Change some settings, starting from what is saved now.
    @discardableResult
    public func changeProfile(_ change: @Sendable (inout Profile) throws -> Void) throws -> Profile {
        try database.write { db in
            var profile = try self.profile(db)
            try change(&profile)
            try self.saveProfile(db, profile)
            return try self.profile(db)
        }
    }

    func saveProfile(_ db: Database, _ given: Profile) throws {
        let old = try self.profile(db)
        let new = try given.checked()
        try db.execute(
            sql: """
                UPDATE profile SET pay_min = :pay_min, pay_max = :pay_max, desired_salary = :desired_salary, years_min = :years_min,
                  years_max = :years_max, workplaces = :workplaces, prefer_remote = :prefer_remote, preferred_places = :preferred_places,
                  anywhere_in_us = :anywhere_in_us, notes = :notes, job_titles = :job_titles, industries = :industries,
                  find_companies = :find_companies, updated_at = :now
                """,
            arguments: [
                "pay_min": new.payMin, "pay_max": new.payMax, "desired_salary": new.desiredSalary, "years_min": new.yearsMin,
                "years_max": new.yearsMax, "workplaces": try Self.json(new.workplaces), "prefer_remote": new.preferRemote,
                "preferred_places": try Self.json(new.preferredPlaces), "anywhere_in_us": new.anywhereInUs, "notes": new.notes,
                "job_titles": try Self.json(new.jobTitles), "industries": try Self.json(new.industries),
                "find_companies": new.findCompanies, "now": now.micros,
            ])
        if old.jobTitles != new.jobTitles {
            // Companies without a matching job wait a month for their next look. They may well have one now.
            try db.execute(sql: "UPDATE candidates SET checked_at = NULL WHERE state = 'waiting'")
        }
        if new.needsNewReading(after: old) { try requestCheck(db, reader: .finder) }
    }
}
