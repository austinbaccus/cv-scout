import Foundation

/// The passwords of the accounts that agents make on job sites.
///
/// Agents never see them. They type a password's name, and the Playwright MCP server, which reads this file, types the password in its
/// place. It only reads the file when it starts, so the file always has unused passwords in it, for the accounts to come.
struct SitePasswords {
    /// How many unused ones there are for the accounts to come.
    static let spare = 200
    private static let about = """
        # Passwords of the accounts that agents make for you on job sites. CV Scout's Accounts page shows which is which.
        # Keep this file to yourself, and don't change it.

        """

    let file: URL

    /// In the order they were made.
    func all() throws -> [(name: String, password: String)] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { return nil }
            return (String(line[..<equals]), String(line[line.index(after: equals)...]))
        }
    }

    /// Adds unused ones until there are enough.
    func fill(besides used: Set<String>) throws {
        let all = try all()
        let missing = Self.spare - all.count { !used.contains($0.name) }
        if missing > 0 { try save(all + (0..<missing).map { _ in (Self.name(), Self.password()) }) }
    }

    func remove(_ name: String) throws { try save(try all().filter { $0.name != name }) }

    /// Only the user's own account on this computer can read it. A stop halfway leaves the old file.
    private func save(_ passwords: [(name: String, password: String)]) throws {
        let new = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent)-\(UUID().uuidString)")
        let descriptor = open(new.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Problem.invalid("CV Scout can't save the passwords of accounts") }
        let out = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try out.write(contentsOf: Data((Self.about + passwords.map { "\($0.name)=\($0.password)\n" }.joined()).utf8))
            try out.synchronize()
            try out.close()
            guard rename(new.path, file.path) == 0 else { throw Problem.invalid("CV Scout can't save the passwords of accounts") }
        } catch {
            try? FileManager.default.removeItem(at: new)
            throw error
        }
    }

    /// Not numbered, so a name never comes back with another password. A browser that started earlier would type the old one.
    private static func name() -> String { "CV_SCOUT_PASSWORD_" + String((0..<10).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! }) }

    /// With what sites ask for: small and capital letters, digits and a sign. None of the signs means something in this kind of file.
    private static func password() -> String {
        let kinds = ["abcdefghijkmnpqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ", "23456789", "!@*-_"]
        let letters = kinds.dropLast().joined()
        return String((kinds.map { $0.randomElement()! } + (0..<16).map { _ in letters.randomElement()! }).shuffled())
    }
}
