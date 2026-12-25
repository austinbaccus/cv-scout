import Foundation
import GRDB

public struct StorageUse: Sendable, Equatable {
    public let databaseBytes: Int
    public let resumesBytes: Int
    public let oldResumes: Int
    public let oldResumesBytes: Int
    public let oldDescriptions: Int
    public let oldDescriptionsBytes: Int
}

public struct Cleared: Sendable, Equatable {
    public let resumes: Int
    public let resumesBytes: Int
    public let descriptions: Int
}

/// Clearing what nothing needs any more.
///
/// Only the user starts this, in Settings. It never touches an application, the resume that was sent with one, the user's
/// documents and answers, or a file in the resumes folder that the app didn't make.
extension Store {
    /// A posting sometimes comes back after a few days, so a job isn't over right away.
    public static let keepDays = 30

    /// Jobs that were never applied to, and that closed or were rejected and not seen since. A job whose application may have been
    /// sent is kept until the user has checked.
    private static let over = """
        (NOT EXISTS (SELECT 1 FROM applications a WHERE a.job_id = j.id)
          AND NOT EXISTS (SELECT 1 FROM drafts d WHERE d.job_id = j.id AND d.state IN ('sending', 'unknown'))
          AND (j.closed_at < :before OR (j.status = 'rejected' AND j.last_seen_at < :before)))
        """

    /// Resumes that a newer finished one replaced, and those of jobs that are over. One that went out with an application stays.
    private static let oldResumes = """
          FROM resumes r JOIN jobs j ON j.id = r.job_id
         WHERE r.state <> 'waiting' AND NOT EXISTS (SELECT 1 FROM applications a WHERE a.resume = r.file)
           AND NOT EXISTS (SELECT 1 FROM drafts d WHERE d.job_id = j.id AND d.state IN ('sending', 'unknown'))
           AND (\(over) OR EXISTS (SELECT 1 FROM resumes n WHERE n.job_id = r.job_id AND n.id > r.id AND n.state = 'ready'))
        """

    private var before: StatementArguments { ["before": now.addingTimeInterval(-Double(Self.keepDays) * day).micros] }

    private func size(_ file: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// How much space is in use, and what clearing would free.
    public func storageUse() throws -> StorageUse {
        try database.read { db in
            // Files that were already deleted by hand don't count.
            let files = try String.fetchAll(db, sql: "SELECT r.file \(Self.oldResumes) AND r.file IS NOT NULL", arguments: self.before)
                .compactMap { try? self.resumeFile($0) }
            let texts = try Row.fetchOne(
                db,
                sql: """
                    SELECT count(*) AS count, coalesce(sum(octet_length(j.description)), 0) AS bytes FROM jobs j
                     WHERE j.description IS NOT NULL AND \(Self.over)
                    """, arguments: self.before)!
            let pages = try Int.fetchOne(db, sql: "PRAGMA page_count")! * Int.fetchOne(db, sql: "PRAGMA page_size")!
            return StorageUse(
                databaseBytes: pages, resumesBytes: self.resumeFiles().reduce(0) { $0 + $1.size }, oldResumes: files.count,
                oldResumesBytes: files.reduce(0) { $0 + self.size($1) }, oldDescriptions: texts["count"], oldDescriptionsBytes: texts["bytes"])
        }
    }

    /// Delete what `storageUse` counts as old. The jobs themselves stay, or the finder would bring them back as new.
    @discardableResult
    public func clearOldFiles() throws -> Cleared {
        let cleared = try database.write { db in
            let names = try String.fetchAll(db, sql: "SELECT r.file \(Self.oldResumes) AND r.file IS NOT NULL", arguments: self.before)
            try db.execute(sql: "DELETE FROM resumes WHERE id IN (SELECT r.id \(Self.oldResumes))", arguments: self.before)
            try db.execute(
                sql: "UPDATE jobs AS j SET description = NULL WHERE j.description IS NOT NULL AND \(Self.over)", arguments: self.before)
            let descriptions = db.changesCount
            // Last, so a database error deletes no files. If a file can't be deleted, the records stay and it can be tried again.
            let files = names.compactMap { try? self.resumeFile($0) }
            var freed = 0
            for file in files {
                let size = self.size(file)
                do { try FileManager.default.removeItem(at: file) } catch {
                    throw Problem.invalid("CV Scout can't delete from the resumes folder (\(error.localizedDescription))")
                }
                freed += size
                self.removeIfEmpty(file.deletingLastPathComponent())
            }
            return Cleared(resumes: files.count, resumesBytes: freed, descriptions: descriptions)
        }
        // Gives the space back to the disk. It can wait for the next time if something else is reading.
        if cleared.descriptions > 0 { try? database.vacuum() }
        return cleared
    }

    private func removeIfEmpty(_ folder: URL) {
        let isRoot = folder.standardizedFileURL.path == folders.resumes.resolvingSymlinksInPath().standardizedFileURL.path
        // The user may keep something else in it.
        if !isRoot, (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
