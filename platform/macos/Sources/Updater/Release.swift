import Foundation

/// A version of the app that is on GitHub.
public struct Release: Sendable, Equatable {
    public let version: String
    /// What a person can open to download it themselves.
    public let page: URL
    public let file: URL
    public let sha256: String

    /// Releases of this app. The others in the repository are the portable version's.
    private static let tag = "mac-v"

    private struct Listed: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            let digest: String?
        }
        let tag_name: String
        let html_url: URL
        let draft: Bool?
        let assets: [Asset]
    }

    /// The newest release in GitHub's list, if it's newer than `version`.
    public static func newest(in list: Data, after version: String) throws -> Release? {
        let mine = numbers(version)
        return try JSONDecoder().decode([Listed].self, from: list).compactMap { release -> Release? in
            guard release.draft != true, release.tag_name.hasPrefix(tag), let file = release.assets.first(where: { $0.name.hasSuffix(".dmg") }),
                let digest = file.digest, digest.hasPrefix("sha256:")
            else { return nil }
            return Release(
                version: String(release.tag_name.dropFirst(tag.count)), page: release.html_url, file: file.browser_download_url,
                sha256: String(digest.dropFirst("sha256:".count)))
        }
        .filter { isOrdered(mine, numbers($0.version)) }
        .max { isOrdered(numbers($0.version), numbers($1.version)) }
    }

    /// "0.3.10" is newer than "0.3.9".
    private static func numbers(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }
    private static func isOrdered(_ a: [Int], _ b: [Int]) -> Bool { a.lexicographicallyPrecedes(b) }
}
