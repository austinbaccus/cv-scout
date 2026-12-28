import AgentServer
import AppKit
import CVScoutCore
import JobFinder
import ResumeMaker
import SwiftUI
import SystemConfiguration

/// The pages, in the order of the sidebar.
enum Page: String, CaseIterable, Identifiable {
    case jobs, stats, applications, sources, aboutMe, mcp

    var id: Self { self }

    var name: String {
        switch self {
        case .jobs: "Jobs"
        case .stats: "Stats"
        case .applications: "Applications"
        case .sources: "Sources"
        case .aboutMe: "About Me"
        case .mcp: "MCP"
        }
    }

    var icon: String {
        switch self {
        case .jobs: "briefcase"
        case .stats: "chart.bar"
        case .applications: "paperplane"
        case .sources: "globe"
        case .aboutMe: "person.crop.circle"
        case .mcp: "point.3.connected.trianglepath.dotted"
        }
    }
}

/// Where the app keeps its files. It's not the portable version's folder, so both can be installed.
enum DataFolder {
    /// Claude Code's own folder, for its slash commands and settings.
    static let claude = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude")

    static let url: URL = {
        if let path = ProcessInfo.processInfo.environment["CV_SCOUT_DATA"], !path.isEmpty { return URL(filePath: path) }
        return URL.applicationSupportDirectory.appending(path: "CV Scout for Mac")
    }()

    /// What the app ships with. When it runs without being built as an app, that's this repository.
    static let shipped: URL = {
        if let resources = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: resources.appending(path: "instructions").path) {
            return resources
        }
        return URL(filePath: #filePath).appending(path: "../../../../..").standardizedFileURL
    }()

    static let fonts: URL = {
        let built = shipped.appending(path: "Fonts")
        return FileManager.default.fileExists(atPath: built.path) ? built : shipped.appending(path: "shared/fonts")
    }()

    /// What agents are told about each tool.
    static let catalog: URL = {
        let built = shipped.appending(path: "mcp.json")
        return FileManager.default.fileExists(atPath: built.path) ? built : shipped.appending(path: "shared/mcp.json")
    }()

    /// The company boards that the finder starts with.
    static var companies: URL? {
        ["companies.csv", "shared/companies.csv"].map { shipped.appending(path: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// What the whole window shares.
@MainActor @Observable
final class AppModel {
    enum State {
        case ready(Store)
        case failed(String)
    }

    enum ServerState {
        case starting
        case listening(port: Int)
        /// It keeps trying, because the other program may stop.
        case failed(String)
    }

    private(set) var state = State.failed("Starting…")
    private(set) var server = ServerState.starting
    var page = Page.jobs
    let updates = Updates()

    /// Remembered, and shown the first time.
    var isSidebarShown = UserDefaults.standard.object(forKey: "isSidebarShown") as? Bool ?? true {
        didSet { UserDefaults.standard.set(isSidebarShown, forKey: "isSidebarShown") }
    }

    @ObservationIgnored private var lock: InstanceLock?
    @ObservationIgnored private var steps: [Task<Void, Never>] = []
    @ObservationIgnored private var serving: Task<Void, Never>?
    @ObservationIgnored private var finding: Task<Void, Never>?
    @ObservationIgnored private var staysAwake: (any NSObjectProtocol)?

    func open() {
        do {
            try FileManager.default.createDirectory(at: DataFolder.url, withIntermediateDirectories: true)
            Log.write("CV Scout \(AppVersion.current) starts")
            guard let lock = InstanceLock(DataFolder.url.appending(path: "lock")) else {
                Log.write("Another copy uses the data folder")
                if let other = Self.otherCopy() {
                    other.activate()
                    exit(0)
                }
                state = .failed("Another copy of CV Scout uses the same data. Quit that one, and open this one again.")
                return
            }
            self.lock = lock
            let folders = Store.Folders(
                database: DataFolder.url.appending(path: "cv-scout.sqlite"), resumes: DataFolder.url.appending(path: "resumes"),
                shared: DataFolder.shipped)
            let store = try Store(folders)
            state = .ready(store)
            Log.write("The data is open")
            startSteps(store)
        } catch {
            Log.write("The data can't be opened", error)
            state = .failed("CV Scout can't open its data. \(error.localizedDescription)")
        }
    }

    /// Finds jobs and makes resumes in the background for as long as the app runs, also without a window.
    private func startSteps(_ store: Store) {
        applySettings()
        steps.append(Task { await updates.keepLooking() })
        // Without this, macOS slows the app down so much when its window is closed that the steps nearly stop. The Mac can still sleep.
        staysAwake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Looking for jobs")
        do {
            let maker = try ResumeMaker(store: store, fonts: DataFolder.fonts) { Log.write($0) }
            steps.append(Task.detached(priority: .utility) { await maker.run() })
        } catch {
            Log.write("The resume maker can't start", error)
        }
    }

    /// Starts the MCP server and the finder with the current settings, and stops the ones that ran with the old settings.
    func applySettings() {
        guard case .ready(let store) = state else { return }
        serving = Task { [old = serving] in
            // First it has to let go of the port.
            old?.cancel()
            await old?.value
            await serveAgents(store)
        }
        // The build server shouldn't bother job sites.
        guard ProcessInfo.processInfo.environment["CV_SCOUT_FINDER"] != "off" else { return }
        let finder = Finder(store: store, companies: DataFolder.companies, interval: TimeInterval(FinderSettings.hours) * 3600) { Log.write($0) }
        finding = Task.detached(priority: .utility) { [old = finding] in
            old?.cancel()
            await old?.value
            await finder.run()
        }
    }

    /// Runs the MCP server until the task is cancelled.
    private func serveAgents(_ store: Store) async {
        let settings = ServerSettings.current
        server = .starting
        while !Task.isCancelled {
            do {
                let running = try await AgentServer(
                    store: store, catalog: DataFolder.catalog, version: AppVersion.current, settings: settings,
                    claude: DataFolder.claude, report: { Log.write($0, $1) })
                server = .listening(port: running.port)
                Log.write("The MCP server listens on port \(running.port)")
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
                await running.stop()
            } catch {
                if case .starting = server { Log.write("The MCP server can't use port \(settings.port) yet", error) }
                server = .failed("Agents can't connect, because another program uses port \(settings.port). It may be CV Scout Portable.")
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func close() {
        (steps + [serving, finding].compactMap { $0 }).forEach { $0.cancel() }
        if case .ready(let store) = state { try? store.database.close() }
        Log.write("CV Scout quits")
    }

    static func otherCopy() -> NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first { $0 != .current }
    }
}

/// Who can connect to the MCP server, and where.
enum ServerSettings {
    static var current: AgentServer.Settings {
        let saved = UserDefaults.standard
        let port = ProcessInfo.processInfo.environment["CV_SCOUT_PORT"].flatMap(Int.init) ?? saved.integer(forKey: "port")
        return .init(
            port: (1...65535).contains(port) ? port : 8080, isOpenToNetwork: saved.bool(forKey: "isOpenToNetwork"),
            allowedHosts: Set((saved.stringArray(forKey: "allowedHosts") ?? []).map { $0.lowercased() }))
    }

    static func save(_ settings: AgentServer.Settings) {
        let saved = UserDefaults.standard
        saved.set(settings.port, forKey: "port")
        saved.set(settings.isOpenToNetwork, forKey: "isOpenToNetwork")
        saved.set(settings.allowedHosts.sorted(), forKey: "allowedHosts")
    }

    /// Where agents connect. From other computers, this Mac is reached under its name on the network.
    static var address: String {
        let settings = current
        let name = settings.isOpenToNetwork ? SCDynamicStoreCopyLocalHostName(nil).map { "\($0 as String).local" } : nil
        return "http://\(name ?? "127.0.0.1"):\(settings.port)/mcp"
    }
}

enum FinderSettings {
    static let choices = [1, 3, 6, 12, 24]

    /// How long after a site was read it's read again.
    static var hours: Int {
        get { UserDefaults.standard.object(forKey: "finderHours") as? Int ?? 6 }
        set { UserDefaults.standard.set(newValue, forKey: "finderHours") }
    }
}

enum AppVersion {
    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "(not built)"
}

/// Makes sure that only one copy of the app uses the data folder. macOS lets go of it by itself when the app ends, however it ends.
final class InstanceLock {
    private let file: Int32

    init?(_ url: URL) {
        file = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(file)
            return nil
        }
    }

    deinit { Darwin.close(file) }
}

/// What the app did, to send along with a bug report. Never write anything about the user or their jobs here.
enum Log {
    static let file = DataFolder.url.appending(path: "logs/app.log")
    private static let queue = DispatchQueue(label: "log")
    private static let largest = 1_000_000

    /// Of an error only its kind is written, because its message can have personal details.
    static func write(_ text: String, _ error: (any Error)? = nil) {
        let kind = error.map { " (\(type(of: $0)), \(($0 as NSError).domain) \(($0 as NSError).code))" } ?? ""
        let line = Data("\(Date.now.formatted(.iso8601)) \(text)\(kind)\n".utf8)
        queue.sync {
            let files = FileManager.default
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > largest {
                let old = file.deletingLastPathComponent().appending(path: "app.old.log")
                try? files.removeItem(at: old)
                try? files.moveItem(at: file, to: old)
            }
            if !files.fileExists(atPath: file.path) { files.createFile(atPath: file.path, contents: nil) }
            guard let out = try? FileHandle(forWritingTo: file) else { return }
            defer { try? out.close() }
            _ = try? out.seekToEnd()
            try? out.write(contentsOf: line)
        }
    }
}
