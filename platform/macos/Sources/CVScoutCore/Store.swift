import Foundation
import GRDB
import Synchronization

/// The records and the rules about them. Pages, the finder, the resume maker and the MCP server all use this, and nothing else
/// opens the database.
public final class Store: Sendable {
    /// Where the app keeps its files.
    public struct Folders: Sendable {
        public var database: URL
        public var resumes: URL
        /// What the app ships with: `docs` and `instructions`.
        public var shared: URL

        public init(database: URL, resumes: URL, shared: URL) {
            (self.database, self.resumes, self.shared) = (database, resumes, shared)
        }

        /// The passwords of accounts on job sites, for the browser that agents use.
        public var passwords: URL { database.deletingLastPathComponent().appending(path: "site-passwords.env") }
    }

    /// Changes with every import. A step gets it with its work and gives it back with the result, so that a site or resume it
    /// started on before the import isn't mistaken for the one that has the same number now.
    public struct DataID: Sendable, Hashable { let value = UUID() }

    /// Work for a step.
    public struct Handout<Item: Sendable>: Sendable {
        public let dataID: DataID
        public let items: [Item]
    }

    public let database: DatabasePool
    public let folders: Folders
    let links: LinkChecker
    let clock: @Sendable () -> Date
    private let currentData = Mutex(DataID())

    public init(_ folders: Folders, links: LinkChecker = LinkChecker(), clock: @escaping @Sendable () -> Date = { .now }) throws {
        self.folders = folders
        self.links = links
        self.clock = clock
        try FileManager.default.createDirectory(at: folders.database.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.busyMode = .timeout(30)
        configuration.prepareDatabase { db in
            db.add(function: Self.fold)
            db.add(function: Self.isRemote)
        }
        database = try DatabasePool(path: folders.database.path, configuration: configuration)
        let migrator = Schema.migrator
        if try database.read(migrator.hasBeenSuperseded) {
            throw Problem.invalid("The data was saved by a newer version of CV Scout. Update the app to open it")
        }
        try migrator.migrate(database)
        // The browser that agents use doesn't start without this file. If it can't be written, only accounts don't work.
        try? database.read(fillPasswords)
    }

    // MARK: Helpers for the other files

    public var now: Date { clock() }

    public var dataID: DataID { currentData.withLock { $0 } }

    func renewDataID() { currentData.withLock { $0 = DataID() } }

    /// Call this inside a write, so that no import can come in between.
    func check(_ handedOut: DataID?) throws {
        if let handedOut, handedOut != dataID { throw Problem.invalid("Other data was imported since this was handed out") }
    }

    /// Lower case in every language. SQLite's own only knows English.
    private static let fold = DatabaseFunction("fold", argumentCount: 1, pure: true) { values in
        String.fromDatabaseValue(values[0])?.lowercased()
    }

    /// Some postings only say in the location that a job is remote.
    private static let isRemote = DatabaseFunction("is_remote", argumentCount: 2, pure: true) { values in
        if let workplace = String.fromDatabaseValue(values[0]) { return workplace == "remote" }
        guard let location = String.fromDatabaseValue(values[1]) else { return false }
        return joinWords(location.lowercased(), keeping: \.isWord).split(separator: " ").contains("remote")
    }

    static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

let day: TimeInterval = 86_400
