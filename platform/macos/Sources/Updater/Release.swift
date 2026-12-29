import Foundation

/// A version of the app that is on GitHub.
public struct Release: Sendable, Equatable {
    public let version: String
    /// What a person can open to download it themselves.
    public let page: URL
    public let file: URL
    public let sha256: String

    /// Each release has the apps for all platforms. Up to 0.4.118 this app had its own, with tags that start with "mac-v".
    private static let tag = "v"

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
        return try JSONDecoder().decode([Listed].self, from: list).compactMap { release -> Release? in
            let version = String(release.tag_name.dropFirst(tag.count))
            // The portable version is a disk image too.
            guard release.draft != true, release.tag_name.hasPrefix(tag),
                let file = release.assets.first(where: { $0.name == "CV-Scout-\(version).dmg" }), let digest = file.digest, digest.hasPrefix("sha256:")
            else { return nil }
            return Release(
                version: version, page: release.html_url, file: file.browser_download_url, sha256: String(digest.dropFirst("sha256:".count)))
        }
        .filter { isNewer($0.version, than: version) }
        .max { isNewer($1.version, than: $0.version) }
    }

    /// "0.3.10" is newer than "0.3.9".
    static func isNewer(_ version: String, than other: String) -> Bool { numbers(other).lexicographicallyPrecedes(numbers(version)) }
    private static func numbers(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }
}
