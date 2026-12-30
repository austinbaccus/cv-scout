import Foundation
import Testing

@testable import Updater

/// A release as GitHub lists it, with the apps for all platforms.
private func listed(_ tag: String, file: String? = nil, digest: String? = "sha256:ab", draft: Bool = false) -> [String: Any] {
    let version = tag.drop { !$0.isNumber }
    let names = ["CV-Scout-Portable-\(version)-arm64.dmg", "CV-Scout-Setup.exe", file ?? "CV-Scout-\(version).dmg"]
    return [
        "tag_name": tag, "html_url": "https://example.com/\(tag)", "draft": draft,
        "assets": names.map { ["name": $0, "browser_download_url": "https://example.com/\($0)", "digest": digest as Any? ?? NSNull()] },
    ]
}

@Suite struct UpdaterTests {
    private func newest(_ releases: [[String: Any]], after version: String = "0.3.9") throws -> String? {
        try Release.newest(in: JSONSerialization.data(withJSONObject: releases), after: version)?.version
    }

    @Test func onlyNewerReleasesOfThisAppCount() throws {
        #expect(try newest([listed("mac-v0.4.1"), listed("v0.3.10"), listed("v0.3.11"), listed("v0.3.2")]) == "0.3.11")
        #expect(try newest([listed("v0.3.9"), listed("mac-v9.0.0"), listed("windows-v9.0.0")]) == nil)
        #expect(try newest([listed("v1.0.0", draft: true), listed("v1.0.1", digest: nil), listed("v1.0.2", file: "a.zip")]) == nil)
        #expect(try newest([]) == nil)
        #expect(throws: (any Error).self) { try Release.newest(in: Data("{}".utf8), after: "0.3.9") }
    }

    @Test func thePortableVersionIsNotTaken() throws {
        let release = try Release.newest(in: JSONSerialization.data(withJSONObject: [listed("v0.4.1")]), after: "0.3.9")
        #expect(release?.file.lastPathComponent == "CV-Scout-0.4.1.dmg")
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

    /// Makes apps with these versions, settles the name of the first one, and says what is left.
    private func settle(_ apps: (name: String, id: String, version: String)...) throws -> (moved: String?, left: [String], discarded: [String]) {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "name \(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        for app in apps {
            let contents = folder.appending(path: "\(app.name).app/Contents")
            try files.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": app.id, "CFBundleShortVersionString": app.version], format: .xml, options: 0
            ).write(to: contents.appending(path: "Info.plist"))
        }
        var discarded: [String] = []
        let moved = try Name.settle(folder.appending(path: "\(apps[0].name).app")) {
            discarded.append($0.lastPathComponent)
            try files.removeItem(at: $0)
        }
        return (moved?.lastPathComponent, try files.contentsOfDirectory(atPath: folder.path).sorted(), discarded)
    }

    @Test func theAppTakesItsNewName() throws {
        let alone = try settle(("CV Scout Preview", "mac", "0.4.1"))
        #expect(alone == ("CV Scout.app", ["CV Scout.app"], []))
        let named = try settle(("CV Scout", "mac", "0.4.1"))
        #expect(named == (nil, ["CV Scout.app"], []))
    }

    @Test func onlyOneCopyStays() throws {
        let updated = try settle(("CV Scout Preview", "mac", "0.4.2"), ("CV Scout", "mac", "0.4.1"))
        #expect(updated == ("CV Scout.app", ["CV Scout.app"], ["CV Scout.app"]))
        let downloaded = try settle(("CV Scout", "mac", "0.4.1"), ("CV Scout Preview", "mac", "0.3.15"))
        #expect(downloaded == (nil, ["CV Scout.app"], ["CV Scout Preview.app"]))
    }

    @Test func newerCopiesAndThePortableVersionStay() throws {
        let both = ["CV Scout Preview.app", "CV Scout.app"]
        let portable = try settle(("CV Scout Preview", "mac", "0.4.1"), ("CV Scout", "portable", "0.2.24"))
        #expect(portable == (nil, both, []))
        let newer = try settle(("CV Scout Preview", "mac", "0.4.1"), ("CV Scout", "mac", "0.4.10"))
        #expect(newer == (nil, both, []))
        let newerPreview = try settle(("CV Scout", "mac", "0.4.1"), ("CV Scout Preview", "mac", "0.4.2"))
        #expect(newerPreview == (nil, both, []))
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
        (running.executableURL, running.arguments) = (URL(filePath: "/bin/sleep"), ["60"])
        try running.run()
        defer { running.terminate() }

        try Updater(app: app, version: "1", folder: folder.appending(path: "update"))
            .startSwitching(from: running.processIdentifier, new: new, old: old, environment: ["PATH": "\(bin.path):/usr/bin:/bin"])
        try await Task.sleep(for: .milliseconds(500))
        #expect(try String(contentsOf: app.appending(path: "version"), encoding: .utf8) == "old" && !files.fileExists(atPath: opened.path))
        // Not after a set time, because a busy computer can take longer to get here.
        running.terminate()
        running.waitUntilExit()
        for _ in 0..<100 where !files.fileExists(atPath: opened.path) { try await Task.sleep(for: .milliseconds(100)) }
        #expect(files.fileExists(atPath: opened.path))
        #expect(try String(contentsOf: app.appending(path: "version"), encoding: .utf8) == (isThere ? "new" : "old"))
        #expect(!files.fileExists(atPath: new.path) && !files.fileExists(atPath: old.path))
    }
}
