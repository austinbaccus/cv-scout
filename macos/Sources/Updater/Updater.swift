import Crypto
import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public struct UpdateProblem: LocalizedError, Equatable {
    public let errorDescription: String?

    init(_ text: String) { errorDescription = text }
}

/// Finds a newer release of the app on GitHub, and puts it in the place of this one.
public struct Updater: Sendable {
    public static let releases = URL(string: "https://api.github.com/repos/austinbaccus/cv-scout/releases?per_page=100")!

    /// Runs on its own once the app has quit: $1 is the app's process, $2 the app, $3 the new one, and $4 where the old one goes meanwhile.
    /// If the new one can't be put in place, the old one comes back.
    static let switching = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$4"
        if mv "$2" "$4"; then mv "$3" "$2" || mv "$4" "$2"; fi
        rm -rf "$3" "$4"
        open "$2"
        """

    private let list: URL
    private let app: URL
    private let version: String
    private let folder: URL

    /// - Parameters:
    ///   - app: This app, which is replaced.
    ///   - folder: For the download. It's emptied each time.
    public init(app: URL, version: String, folder: URL, list: URL = Updater.releases) {
        (self.app, self.version, self.folder, self.list) = (app, version, folder, list)
    }

    /// The newest release, if it's newer than this app.
    public func find() async throws -> Release? {
        var request = URLRequest(url: list, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("cv-scout", forHTTPHeaderField: "User-Agent")
        let (data, answer) = try await URLSession.shared.data(for: request)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateProblem("GitHub didn’t answer. Try again later.") }
        return try Release.newest(in: data, after: version)
    }

    private var tried: URL { folder.appending(path: "tried") }

    /// Whether this release was installed before, and this is still the old app.
    public func hasFailed(_ release: Release) -> Bool { (try? String(contentsOf: tried, encoding: .utf8)) == release.version }

    /// Gets the release ready next to this app. It takes over when this app has quit, which the caller has to do.
    public func install(_ release: Release) async throws {
        // macOS runs an app that wasn't moved out of its download from a hidden, read-only place.
        let place = app.deletingLastPathComponent()
        if app.pathComponents.contains("AppTranslocation") || !FileManager.default.isWritableFile(atPath: place.path) {
            throw UpdateProblem("The app can’t replace itself where it is now. Move it to the Applications folder, and open it there.")
        }
        let new = place.appending(path: ".\(app.deletingPathExtension().lastPathComponent).new.app")
        let old = place.appending(path: ".\(app.deletingPathExtension().lastPathComponent).old.app")
        try? FileManager.default.removeItem(at: new)
        do {
            try await unpack(release, to: new)
            try release.version.write(to: tried, atomically: true, encoding: .utf8)
            try startSwitching(from: ProcessInfo.processInfo.processIdentifier, new: new, old: old)
        } catch {
            try? FileManager.default.removeItem(at: new)
            throw error
        }
    }

    private func unpack(_ release: Release, to new: URL) async throws {
        try? FileManager.default.removeItem(at: folder)
        let image = folder.appending(path: "new.dmg"), disk = folder.appending(path: "disk")
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        let (download, answer) = try await URLSession.shared.download(from: release.file)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateProblem("The download failed. Try again later.") }
        try FileManager.default.moveItem(at: download, to: image)
        try Self.check(image, is: release)
        try await Self.run("/usr/bin/hdiutil", "attach", image.path, "-nobrowse", "-readonly", "-mountpoint", disk.path)
        do {
            try await Self.run("/usr/bin/ditto", disk.appending(path: app.lastPathComponent).path, new.path)
        } catch {
            try? await Self.run("/usr/bin/hdiutil", "detach", disk.path, "-force")
            throw error
        }
        try? await Self.run("/usr/bin/hdiutil", "detach", disk.path, "-force")
        try? FileManager.default.removeItem(at: image)
        try await Self.run("/usr/bin/codesign", "--verify", "--strict", new.path)
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: new.appending(path: "Contents/Info.plist")), format: nil)
        guard (info as? [String: Any])?["CFBundleShortVersionString"] as? String == release.version else {
            throw UpdateProblem("The download isn’t the version it should be. Try again later.")
        }
    }

    /// The file has to be the one that GitHub lists for the release.
    static func check(_ file: URL, is release: Release) throws {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var hash = SHA256()
        while let data = try reader.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == release.sha256.lowercased() else {
            throw UpdateProblem("The download was damaged on the way. Try again.")
        }
    }

    func startSwitching(from process: Int32, new: URL, old: URL, environment: [String: String]? = nil) throws {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", Self.switching, "sh", String(process), app.path, new.path, old.path]
        if let environment { shell.environment = environment }
        (shell.standardInput, shell.standardOutput, shell.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        try shell.run()
    }

    private static func run(_ program: String, _ arguments: String...) async throws {
        let status = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int32, any Error>) in
            let process = Process()
            process.executableURL = URL(filePath: program)
            process.arguments = arguments
            (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
        if status != 0 { throw UpdateProblem("The update couldn’t be installed: \(URL(filePath: program).lastPathComponent) failed.") }
    }
}
