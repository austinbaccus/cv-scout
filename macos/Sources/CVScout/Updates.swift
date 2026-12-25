import AppKit
import SwiftUI
import Updater

/// Looks for a newer version now and then, and installs it when the user asks for it.
@MainActor @Observable
final class Updates {
    private(set) var release: Release?
    private(set) var isInstalling = false
    private(set) var problem: String?

    @ObservationIgnored private let updater: Updater? = {
        let given = ProcessInfo.processInfo.environment["CV_SCOUT_RELEASES"]
        // The app can only replace itself when it was built as an app.
        guard given != "off", Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return Updater(
            app: Bundle.main.bundleURL, version: AppVersion.current, folder: DataFolder.url.appending(path: "update"),
            list: given.flatMap(URL.init(string:)) ?? Updater.releases)
    }()

    func keepLooking() async {
        while !Task.isCancelled {
            do { try await look() } catch { Log.write("Looking for an update failed", error) }
            try? await Task.sleep(for: .seconds(6 * 3600))
        }
    }

    private func look() async throws {
        guard let updater, !isInstalling else { return }
        release = try await updater.find()
        if let release, updater.hasFailed(release) { problem = "The last try didn’t replace the app." }
    }

    /// For the menu, which always says what came of it.
    func lookNow() async {
        let alert = NSAlert()
        do {
            guard updater != nil else { throw CocoaError(.featureUnsupported) }
            try await look()
            if let release {
                alert.messageText = "Version \(release.version) is available"
                alert.informativeText = "You have \(AppVersion.current). The app restarts to update itself, and keeps your data."
                alert.addButton(withTitle: "Update")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { await install() }
                return
            }
            alert.messageText = "You have the newest version"
            alert.informativeText = "CV Scout \(AppVersion.current)"
        } catch {
            alert.messageText = "Couldn’t look for an update"
            alert.informativeText = error.localizedDescription
        }
        alert.runModal()
    }

    func install() async {
        guard let updater, let release, !isInstalling else { return }
        (isInstalling, problem) = (true, nil)
        do {
            try await updater.install(release)
            Log.write("Version \(release.version) takes over")
            NSApp.terminate(nil)
        } catch {
            Log.write("The update failed", error)
            (isInstalling, problem) = (false, error.localizedDescription)
        }
    }
}

struct UpdateBanner: View {
    let updates: Updates

    var body: some View {
        if let release = updates.release {
            HStack(spacing: 8) {
                Text(
                    updates.isInstalling
                        ? "Downloading version \(release.version). The app restarts by itself."
                        : ["Version \(release.version) is available.", updates.problem].compactMap { $0 }.joined(separator: " ")
                ).note()
                Spacer(minLength: 0)
                if updates.problem != nil { OutsideButton("Download it yourself", release.page.absoluteString).buttonStyle(.small) }
                Button(updates.isInstalling ? "Updating…" : "Update") { Task { await updates.install() } }
                    .buttonStyle(.scoutPrimary).disabled(updates.isInstalling)
            }
            .padding(12)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.brand))
            .padding(.horizontal, 24).padding(.top, 12)
        }
    }
}
