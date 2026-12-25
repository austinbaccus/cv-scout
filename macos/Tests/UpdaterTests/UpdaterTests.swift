import Foundation
import Testing

@testable import Updater

private func listed(_ tag: String, file: String = "CV-Scout-Preview.dmg", digest: String? = "sha256:ab", draft: Bool = false) -> [String: Any] {
    [
        "tag_name": tag, "html_url": "https://example.com/\(tag)", "draft": draft,
        "assets": [["name": file, "browser_download_url": "https://example.com/\(tag).dmg", "digest": digest as Any? ?? NSNull()]],
    ]
}

@Suite struct UpdaterTests {
    private func newest(_ releases: [[String: Any]], after version: String = "0.3.9") throws -> String? {
        try Release.newest(in: JSONSerialization.data(withJSONObject: releases), after: version)?.version
    }

    @Test func onlyNewerReleasesOfThisAppCount() throws {
        #expect(try newest([listed("v0.4.1"), listed("mac-v0.3.10"), listed("mac-v0.3.11"), listed("mac-v0.3.2")]) == "0.3.11")
        #expect(try newest([listed("mac-v0.3.9"), listed("v9.0.0")]) == nil)
        #expect(try newest([listed("mac-v1.0.0", draft: true), listed("mac-v1.0.1", digest: nil), listed("mac-v1.0.2", file: "a.zip")]) == nil)
        #expect(try newest([]) == nil)
        #expect(throws: (any Error).self) { try Release.newest(in: Data("{}".utf8), after: "0.3.9") }
    }

    @Test func aDamagedDownloadIsRefused() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        func release(_ sha256: String) -> Release {
            Release(version: "1", page: URL(string: "https://example.com")!, file: URL(string: "https://example.com")!, sha256: sha256)
        }
        try Updater.check(file, is: release("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        #expect(throws: UpdateProblem("The download was damaged on the way. Try again.")) { try Updater.check(file, is: release("00")) }
    }

    @Test(arguments: [true, false]) func theNewAppTakesOverOnceTheOldOneQuits(isThere: Bool) async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "update \(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        let app = folder.appending(path: "App.app"), new = folder.appending(path: "new.app"), old = folder.appending(path: "old.app")
        for (place, text) in [(app, "old"), (new, "new")] where place != new || isThere {
            try files.createDirectory(at: place, withIntermediateDirectories: true)
            try text.write(to: place.appending(path: "version"), atomically: true, encoding: .utf8)
        }
        // Stands in for the command that opens apps, and for the running app.
        let bin = folder.appending(path: "bin"), opened = folder.appending(path: "opened")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try "#!/bin/sh\necho \"$1\" > '\(opened.path)'\n".write(to: bin.appending(path: "open"), atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "open").path)
        let running = Process()
        (running.executableURL, running.arguments) = (URL(filePath: "/bin/sleep"), ["2"])
        try running.run()

        try Updater(app: app, version: "1", folder: folder.appending(path: "update"))
            .startSwitching(from: running.processIdentifier, new: new, old: old, environment: ["PATH": "\(bin.path):/usr/bin:/bin"])
        try await Task.sleep(for: .milliseconds(500))
        #expect(try String(contentsOf: app.appending(path: "version"), encoding: .utf8) == "old" && !files.fileExists(atPath: opened.path))
        running.waitUntilExit()
        for _ in 0..<100 where !files.fileExists(atPath: opened.path) { try await Task.sleep(for: .milliseconds(100)) }
        #expect(files.fileExists(atPath: opened.path))
        #expect(try String(contentsOf: app.appending(path: "version"), encoding: .utf8) == (isThere ? "new" : "old"))
        #expect(!files.fileExists(atPath: new.path) && !files.fileExists(atPath: old.path))
    }
}
