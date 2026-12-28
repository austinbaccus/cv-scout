import Foundation
import GRDB

/// The documents about the person using this app. Agents can change them, and every version is kept.
public enum PersonalDocument: String, Codable, Sendable, CaseIterable {
    case experience
    case applicationAnswers = "application-answers"
    case relevantJobs = "relevant-jobs"
}

public struct DocumentVersion: StoredRow, Identifiable {
    public var id: Int64 { version }
    public let version: Int64
    public let note: String
    public let savedAt: Date
    public let characters: Int
}

/// What an agent has to do for one step.
public struct Instructions: Sendable, Identifiable {
    /// In front of a command's name where it's listed next to those of other programs.
    public static let prefix = "cv-"

    public var id: String { name }
    public let name: String
    public let description: String
    let order: Int
    public let text: String
}

/// How the experience document is laid out. The resume maker reads it, and can't make any resume without these parts.
enum ExperienceLayout {
    private static let sections = ["Contact", "Professional experience", "Education and university work", "Projects", "Skills"]
    private static let contactFields = ["Name", "Email", "Phone", "Location"]

    private static func parts(_ text: String) -> [String: String] {
        var found: [String: String] = [:]
        var name: String?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## "), line.count > 3 {
                name = String(line.dropFirst(3))
                found[name!] = ""
            } else if let name {
                found[name]! += line + "\n"
            }
        }
        return found
    }

    static func contact(_ text: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in (parts(text)["Contact"] ?? "").split(separator: "\n") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
            guard cells.count == 4, cells[0].isEmpty, cells[3].isEmpty else { continue }
            if let field = String(cells[1]).orNil, let value = String(cells[2]).orNil { found[field.trimmed] = value.trimmed }
        }
        return found
    }

    static func problems(_ text: String) -> [String] {
        let parts = parts(text), contact = contact(text)
        var problems = sections.filter { parts[$0] == nil }.map { "there is no \"## \($0)\" section" }
        if parts["Contact"] != nil {
            problems += contactFields.filter { contact[$0] == nil }.map { "the Contact table has no \"| \($0) | ... |\" row" }
        }
        return problems
    }
}

extension Store {
    private static let longest = 200_000

    /// Documents that are the same for everybody, such as `job-fit`. They're files that come with the app.
    private func sharedDocuments() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folders.shared.appending(path: "docs").path)) ?? []
        return files.filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }.filter { PersonalDocument(rawValue: $0) == nil }
    }

    /// Every document there is. One of the user's own is missing until it's written.
    public func documentNames() throws -> [String] {
        let missing = try missingDocuments()
        return (PersonalDocument.allCases.filter { !missing.contains($0) }.map(\.rawValue) + sharedDocuments()).sorted()
    }

    /// What still has to be written before the other steps can run.
    public func missingDocuments() throws -> [PersonalDocument] { try database.read(missingDocuments) }

    public func missingDocuments(_ db: Database) throws -> [PersonalDocument] {
        let written = try Set(String.fetchAll(db, sql: "SELECT DISTINCT name FROM document_versions"))
        return PersonalDocument.allCases.filter { !written.contains($0.rawValue) }
    }

    /// A document by its name, as agents ask for it.
    public func document(named name: String, version: Int64? = nil) throws -> String {
        if let personal = PersonalDocument(rawValue: name) { return try document(personal, version: version) }
        guard sharedDocuments().contains(name) else {
            throw Problem.notFound("No such document. There are: \(try documentNames().joined(separator: ", "))")
        }
        if version != nil { throw Problem.invalid("Only the person's own documents have versions") }
        return try String(contentsOf: folders.shared.appending(path: "docs/\(name).md"), encoding: .utf8)
    }

    public func document(_ document: PersonalDocument, version: Int64? = nil) throws -> String {
        try database.read { db in
            guard let version else { return try self.newest(db, document) }
            let sql = "SELECT text FROM document_versions WHERE name = ? AND id = ?"
            guard let text = try String.fetchOne(db, sql: sql, arguments: [document.rawValue, version]) else {
                throw Problem.notFound("\"\(document.rawValue)\" has no version \(version)")
            }
            return text
        }
    }

    /// The current text of a document, for a page that follows it.
    public func text(_ db: Database, of document: PersonalDocument) throws -> String { try newest(db, document) }

    private func newestIfWritten(_ db: Database, _ document: PersonalDocument) throws -> String? {
        try String.fetchOne(
            db, sql: "SELECT text FROM document_versions WHERE name = ? ORDER BY id DESC LIMIT 1", arguments: [document.rawValue])
    }

    func newest(_ db: Database, _ document: PersonalDocument) throws -> String {
        guard let text = try newestIfWritten(db, document) else {
            throw Problem.notFound(
                "\"\(document.rawValue)\" hasn't been written yet. If the user is here, offer to write it with them: call"
                    + " get_instructions(\"set-up\"). If nobody is here, say in your report that the set-up isn't finished, and stop")
        }
        return text
    }

    /// Newest first. The first one is the current text.
    public func versions(of document: PersonalDocument) throws -> [DocumentVersion] {
        try database.read { db in
            try DocumentVersion.fetchAll(
                db,
                sql: """
                    SELECT id AS version, note, saved_at, length(text) AS characters FROM document_versions WHERE name = ?
                    ORDER BY id DESC LIMIT 50
                    """, arguments: [document.rawValue])
        }
    }

    /// Write or replace a whole document.
    @discardableResult
    public func saveDocument(_ document: PersonalDocument, text: String, note: String = "") throws -> DocumentVersion {
        try database.write { try self.addVersion($0, document, text, note) }
    }

    /// Replace one passage, which has to occur exactly once.
    @discardableResult
    public func editDocument(_ document: PersonalDocument, replacing old: String, with new: String, note: String = "") throws -> DocumentVersion {
        try database.write { db in
            let text = try self.newest(db, document)
            switch old.isEmpty ? 0 : text.components(separatedBy: old).count - 1 {
            case 0: throw Problem.invalid("old_text isn't in the document. Copy it exactly as read_document gives it")
            case 1: return try self.addVersion(db, document, text.replacingOccurrences(of: old, with: new), note)
            case let count:
                throw Problem.invalid("old_text is in the document \(count) times. Include more of the text around it")
            }
        }
    }

    /// Write a whole document as part of a bigger change. The same text again doesn't make a new version.
    func replaceDocument(_ db: Database, _ document: PersonalDocument, text: String, note: String) throws {
        if try newestIfWritten(db, document) != text { try addVersion(db, document, text, note) }
    }

    @discardableResult
    private func addVersion(_ db: Database, _ document: PersonalDocument, _ given: String, _ note: String) throws -> DocumentVersion {
        guard let text = given.replacingOccurrences(of: "\r\n", with: "\n").orNil.map({ $0.trimmed + "\n" }) else {
            throw Problem.invalid("The document can't be empty")
        }
        if text.contains("\0") { throw Problem.invalid("The document has characters that can't be saved") }
        if text.unicodeScalars.count > Self.longest {
            throw Problem.invalid("The document can have at most \(Self.longest.formatted(.number.locale(Locale(identifier: "en_US")))) characters")
        }
        let problems = document == .experience ? ExperienceLayout.problems(text) : []
        if !problems.isEmpty {
            throw Problem.invalid("Nothing was saved. The resume maker couldn't read this: \(problems.joined(separator: "; "))")
        }
        try db.execute(
            sql: "INSERT INTO document_versions (name, text, note, saved_at) VALUES (?, ?, ?, ?)",
            arguments: [document.rawValue, text, note.trimmed, now.micros])
        return DocumentVersion(version: db.lastInsertedRowID, note: note.trimmed, savedAt: now, characters: text.unicodeScalars.count)
    }

    /// The user's name, as it is on their resumes.
    func personName(_ db: Database) throws -> String {
        try newestIfWritten(db, .experience).flatMap { ExperienceLayout.contact($0)["Name"] } ?? ""
    }

    // MARK: - Instructions for agents

    /// The steps an agent can do, in the order they're meant to run.
    public func instructions() throws -> [Instructions] {
        let folder = folders.shared.appending(path: "instructions")
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }.map { file in
            let parts = try String(contentsOf: folder.appending(path: file), encoding: .utf8).components(separatedBy: "---\n")
            var facts: [String: String] = [:]
            for line in parts.dropFirst().first?.split(separator: "\n") ?? [] {
                let halves = line.components(separatedBy: ": ")
                facts[halves[0]] = halves.dropFirst().joined(separator: ": ")
            }
            return Instructions(
                name: String(file.dropLast(3)), description: facts["description"] ?? "", order: facts["order"].flatMap(Int.init) ?? .max,
                text: parts.dropFirst(2).joined(separator: "---\n").trimmed)
        }.sorted { ($0.order, $0.name) < ($1.order, $1.name) }
    }

    /// Claude Code's names for the tools that send or change email, with * for any text.
    public func blockedEmailTools() throws -> [String] {
        try String(contentsOf: folders.shared.appending(path: "instructions/blocked-email-tools.txt"), encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)
    }

    /// "/cv-rate-jobs" works like "rate-jobs".
    public func instructions(named name: String) throws -> Instructions {
        let all = try instructions()
        var name = String(name.trimmed.drop { $0 == "/" })
        if name.hasPrefix(Instructions.prefix) { name.removeFirst(Instructions.prefix.count) }
        guard let found = all.first(where: { $0.name == name }) else {
            throw Problem.notFound("No such command. There are: \(all.map(\.name).joined(separator: ", "))")
        }
        return found
    }
}
