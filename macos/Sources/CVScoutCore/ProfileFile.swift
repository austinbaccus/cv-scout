import Foundation

/// The user's profile as one file: their experience, their answers for forms and the jobs they want.
///
/// It moves a profile to another installation, or keeps a copy. The portable version reads and writes the same files.
public struct ProfileFile: Codable, Sendable {
    public enum Part: String, Sendable, CaseIterable {
        case experience
        case formAnswers = "form_answers"
        case jobPreferences = "job_preferences"

        public var name: String { rawValue.replacing("_", with: " ") }
    }

    struct FormAnswers: Codable, Sendable {
        var document: String?
        /// What the user answered in the app, for questions the document doesn't cover.
        var given: [SavedAnswer]?
    }

    struct JobPreferences: Codable, Sendable {
        var document: String?
        var settings: Settings?
    }

    /// All of them are optional, because a file from an older version may not have them.
    struct Settings: Codable, Sendable {
        var payMin, payMax, desiredSalary, yearsMin, yearsMax: Int?
        var workplaces: [Workplace]?
        var preferRemote, anywhereInUs, findCompanies: Bool?
        var preferredPlaces, jobTitles, industries: [String]?
        var notes: String?

        init(_ profile: Profile) {
            (payMin, payMax, desiredSalary) = (profile.payMin, profile.payMax, profile.desiredSalary)
            (yearsMin, yearsMax, workplaces) = (profile.yearsMin, profile.yearsMax, profile.workplaces)
            (preferRemote, anywhereInUs, findCompanies) = (profile.preferRemote, profile.anywhereInUs, profile.findCompanies)
            (preferredPlaces, jobTitles, industries) = (profile.preferredPlaces, profile.jobTitles, profile.industries)
            notes = profile.notes
        }

        func apply(to profile: inout Profile) {
            func set<Value>(_ path: WritableKeyPath<Profile, Value>, _ value: Value?) { if let value { profile[keyPath: path] = value } }
            set(\.payMin, payMin)
            set(\.payMax, payMax)
            set(\.desiredSalary, desiredSalary)
            set(\.yearsMin, yearsMin)
            set(\.yearsMax, yearsMax)
            set(\.workplaces, workplaces)
            set(\.preferRemote, preferRemote)
            set(\.preferredPlaces, preferredPlaces)
            set(\.anywhereInUs, anywhereInUs)
            set(\.notes, notes)
            set(\.jobTitles, jobTitles)
            set(\.industries, industries)
            set(\.findCompanies, findCompanies)
        }
    }

    static let format = "cv-scout-profile"
    /// What it was before the app got its new name. Files from then still work.
    static let oldFormat = "career-blops-profile"
    static let version = 1

    var format: String
    var version: Int
    public let exportedAt: Date?
    var experience: String?
    var formAnswers: FormAnswers?
    var jobPreferences: JobPreferences?

    public var parts: [Part] {
        Part.allCases.filter { part in
            switch part {
            case .experience: experience != nil
            case .formAnswers: formAnswers != nil
            case .jobPreferences: jobPreferences != nil
            }
        }
    }

    public init(reading data: Data) throws {
        struct Header: Decodable { let format: String }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), [Self.format, Self.oldFormat].contains(header.format) else {
            throw Problem.invalid("This isn't a profile that was exported from CV Scout")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = PostgresText.time(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "This isn't a time"))
            }
            return date
        }
        do {
            self = try decoder.decode(ProfileFile.self, from: data)
        } catch let error as DecodingError {
            throw Problem.invalid("The file has a mistake in \(Self.place(of: error))")
        }
        if version > Self.version { throw Problem.invalid("This file is from a newer version of CV Scout. Update this one first") }
    }

    private static func place(of error: DecodingError) -> String {
        let (path, extra): ([any CodingKey], (any CodingKey)?) =
            switch error {
            case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): (context.codingPath, nil)
            case .keyNotFound(let key, let context): (context.codingPath, key)
            @unknown default: ([], nil)
            }
        return (path + [extra].compactMap(\.self)).map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: " → ")
    }

    fileprivate init(experience: String?, formAnswers: FormAnswers?, jobPreferences: JobPreferences?, at date: Date) {
        (format, version, exportedAt) = (Self.format, Self.version, date)
        (self.experience, self.formAnswers, self.jobPreferences) = (experience, formAnswers, jobPreferences)
    }
}

extension Store {
    /// Everything the user has written. A part they haven't written yet is left out.
    public func exportProfile() throws -> Data {
        let file = try database.read { db in
            let missing = try self.missingDocuments(db)
            func text(_ document: PersonalDocument) throws -> String? { missing.contains(document) ? nil : try self.newest(db, document) }
            let given = try self.savedAnswers(db, limit: nil)
            let answers = try text(.applicationAnswers)
            return ProfileFile(
                experience: try text(.experience),
                formAnswers: answers == nil && given.isEmpty ? nil : .init(document: answers, given: given),
                jobPreferences: .init(document: try text(.relevantJobs), settings: .init(try self.profile(db))), at: self.now)
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        // Indented, because people open the file to see what's in it.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(PostgresText.text(date).replacing(" ", with: "T") + ":00")
        }
        return try encoder.encode(file)
    }

    /// Replace the chosen parts with those in the file. All of them, or none.
    public func importProfile(_ file: ProfileFile, parts: Set<ProfileFile.Part> = Set(ProfileFile.Part.allCases)) throws {
        let absent = ProfileFile.Part.allCases.filter { parts.contains($0) && !file.parts.contains($0) }
        if !absent.isEmpty { throw Problem.invalid("The file doesn't have this part: \(absent.map(\.name).joined(separator: ", "))") }
        let note = "Imported from a file"
        try database.write { db in
            if parts.contains(.experience), let text = file.experience { try self.replaceDocument(db, .experience, text: text, note: note) }
            if parts.contains(.formAnswers), let answers = file.formAnswers {
                if let text = answers.document { try self.replaceDocument(db, .applicationAnswers, text: text, note: note) }
                try self.addSavedAnswers(db, answers.given ?? [])
            }
            if parts.contains(.jobPreferences), let preferences = file.jobPreferences {
                if let settings = preferences.settings {
                    var profile = try self.profile(db)
                    settings.apply(to: &profile)
                    try self.saveProfile(db, profile)
                }
                if let text = preferences.document { try self.replaceDocument(db, .relevantJobs, text: text, note: note) }
            }
        }
    }
}
