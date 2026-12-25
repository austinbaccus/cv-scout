import Foundation
import Synchronization

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Whether a stranger can open a link to one of the user's repositories. A private one looks like a missing page to them.
public final class LinkChecker: Sendable {
    public typealias Status = @Sendable (URL) async throws -> Int

    private static let remembered: TimeInterval = 600
    private let status: Status
    private let seen = Mutex<[String: (at: Date, isPublic: Bool)]>([:])

    /// `status` gives the HTTP status of a page, asked for without signing in.
    public init(status: @escaping Status = LinkChecker.ask) { self.status = status }

    /// The GitHub repositories a text links to, as "owner/name".
    static func repositories(in text: String) -> [String] {
        let link = /(?:^|[^\w.\-])(?:https?:\/\/)?(?:www\.)?github\.com\/([\w\-]+\/[\w.\-]*[\w\-])/.ignoresCase()
        var found: [String] = []
        for match in text.matches(of: link) {
            var name = String(match.1)
            if name.lowercased().hasSuffix(".git") { name.removeLast(4) }
            if !found.contains(name) { found.append(name) }
        }
        return found
    }

    /// The repositories in a text that an employer can't open.
    public func hiddenRepositories(in text: String) async -> [String] {
        var hidden: [String] = []
        for name in Self.repositories(in: text) where await !isPublic(name) { hidden.append(name) }
        return hidden
    }

    /// When GitHub can't be asked, the answer is no, to be safe.
    private func isPublic(_ name: String) async -> Bool {
        let key = name.lowercased()
        if let known = seen.withLock({ $0[key] }), -known.at.timeIntervalSinceNow < Self.remembered { return known.isPublic }
        guard let url = URL(string: "https://github.com/\(name)"), let status = try? await status(url) else { return false }
        // Only these say something about the repository. Anything else is GitHub being busy or down.
        guard [200, 404, 451].contains(status) else { return false }
        seen.withLock { $0[key] = (.now, status == 200) }
        return status == 200
    }

    public static func ask(_ url: URL) async throws -> Int {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        request.setValue("cv-scout", forHTTPHeaderField: "User-Agent")
        // No cookies or saved sign-in, so the answer is what an employer would get.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}

extension Store {
    /// Whether an employer can open a link. Only GitHub repositories are checked, because those can be private.
    public func isPublic(_ link: String) async -> Bool { await links.hiddenRepositories(in: link).isEmpty }
}
