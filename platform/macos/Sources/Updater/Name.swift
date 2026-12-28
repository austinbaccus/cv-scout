import Foundation

/// What the app is called on disk. Up to version 0.3 it was CV Scout Preview, and an update is put in the place of the old app, under the
/// name that one had. This gives it the new name, and leaves one copy.
public enum Name {
    static let now = "CV Scout.app"
    static let before = "CV Scout Preview.app"

    /// Runs on its own once the app has quit: $1 is the app's process, and $2 where the app is now.
    private static let opening = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        open "$2"
        """

    /// Call it when no other copy runs, before the app reads anything it ships with.
    /// - Parameter discard: Puts an app in the Trash.
    /// - Returns: Where the app is now if it moved. Then it has to open again from there.
    public static func settle(_ app: URL, discard: (URL) throws -> Void) throws -> URL? {
        let folder = app.deletingLastPathComponent()
        switch app.lastPathComponent {
        case before:
            let new = folder.appending(path: now)
            // The portable version had this name too, and it stays where it is until it's updated.
            if FileManager.default.fileExists(atPath: new.path) {
                guard isOlderCopy(new, of: app) else { return nil }
                try discard(new)
            }
            try FileManager.default.moveItem(at: app, to: new)
            return new
        case now:
            let old = folder.appending(path: before)
            if isOlderCopy(old, of: app) { try discard(old) }
            return nil
        default:
            return nil
        }
    }

    /// Opens the app again once this process has quit.
    public static func open(_ app: URL) throws {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", opening, "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        (shell.standardInput, shell.standardOutput, shell.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        try shell.run()
    }

    /// Whether it's the same app, and not a newer version. The disk image has a link with the old name, which isn't a copy.
    private static func isOlderCopy(_ other: URL, of app: URL) -> Bool {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: other.path)) == nil, let mine = info(app), let its = info(other)
        else { return false }
        return its.id == mine.id && !Release.isNewer(its.version, than: mine.version)
    }

    private static func info(_ app: URL) -> (id: String, version: String)? {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let id = info["CFBundleIdentifier"] as? String, let version = info["CFBundleShortVersionString"] as? String
        else { return nil }
        return (id, version)
    }
}
