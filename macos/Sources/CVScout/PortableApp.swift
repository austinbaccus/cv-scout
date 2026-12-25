import CVScoutCore
import Foundation

/// The portable CV Scout, if it runs on this Mac. Everything in it can be brought over, and it keeps its own data.
enum PortableApp {
    private static var port: Int {
        let settings = URL.applicationSupportDirectory.appending(path: "CV Scout/settings.env")
        let lines = (try? String(contentsOf: settings, encoding: .utf8))?.split(separator: "\n") ?? []
        return lines.first { $0.hasPrefix("PORT=") }.flatMap { Int($0.dropFirst(5).trimmingCharacters(in: .whitespaces)) } ?? 8080
    }

    private static var site: URL { URL(string: "http://127.0.0.1:\(port)/api/")! }

    /// `commands` is something that this app's own server doesn't have, so that isn't taken for the portable one.
    static func isRunning() async -> Bool {
        let request = URLRequest(url: site.appending(path: "commands"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        guard let (data, answer) = try? await URLSession.shared.data(for: request) else { return false }
        return (answer as? HTTPURLResponse)?.statusCode == 200 && String(decoding: data, as: UTF8.self).contains("find-jobs")
    }

    /// The same file as its Export everything makes. The caller deletes it.
    static func export() async throws -> URL {
        let request = URLRequest(url: site.appending(path: "data-file"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 600)
        let (download, answer) = try await URLSession.shared.download(for: request)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw CocoaError(.fileReadUnknown) }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).cvscout")
        try FileManager.default.moveItem(at: download, to: file)
        return file
    }
}
