import CVScoutCore
import Foundation
import MCP

/// Lets agents reach the jobs, sources, applications, resumes and documents, over MCP at `/mcp`.
public final class AgentServer: Sendable {
    public struct Settings: Sendable, Equatable {
        /// 0 picks a free one.
        public var port: Int
        /// Whether other computers on the network can connect, or only this Mac. There is no password.
        public var isOpenToNetwork: Bool
        /// Extra names that the server may be reached under.
        public var allowedHosts: Set<String>

        public init(port: Int = 8080, isOpenToNetwork: Bool = false, allowedHosts: Set<String> = []) {
            (self.port, self.isOpenToNetwork, self.allowedHosts) = (port, isOpenToNetwork, allowedHosts)
        }
    }

    private let server: Server
    private let transport: StatelessHTTPServerTransport
    private let web: WebServer

    /// The port it listens on.
    public var port: Int { web.port }

    /// Starts it. It throws if another program uses the port.
    ///
    /// - Parameters:
    ///   - catalog: `shared/mcp.json`.
    ///   - claude: Claude Code's own folder, to add the slash commands to when an agent connects from this computer. Without it, they aren't.
    ///   - report: Gets what went wrong inside the server, without anything about the user or their jobs.
    public init(
        store: Store, catalog: URL, version: String, settings: Settings = Settings(), claude: URL? = nil,
        report: @escaping @Sendable (String, any Error) -> Void = { _, _ in }
    ) async throws {
        let tools = Tools(store: store, catalog: try Catalog(catalog), emailGuard: try claude.map { try EmailGuard(store: store, claude: $0) })
        server = Server(
            name: "cv-scout", version: version, instructions: tools.catalog.instructions, capabilities: .init(prompts: .init(), tools: .init()))
        // The web server checks Host and Origin, for every address.
        transport = StatelessHTTPServerTransport(validators: [ContentTypeValidator(), ProtocolVersionValidator()])

        // Agents ask for the tools and prompts when they connect, so that is when Claude Code on this computer gets its slash commands.
        // Claude Desktop connects through mcp-remote, which doesn't say who it's for, so they are added whichever agent asks.
        let addCommands: @Sendable (HTTPRequest?) -> Bool = { request in
            guard let claude, request?.value(forHeader: sameComputerHeader) != nil else { return false }
            do {
                return try CommandSkill.add(try store.instructions(), blocked: try store.blockedEmailTools(), to: claude)
            } catch {
                report("The slash commands couldn't be added to Claude Code", error)
                return false
            }
        }
        await server.setHandler(for: ListTools.self) { _, context in
            _ = addCommands(context.httpRequest)
            return .init(tools: tools.catalog.tools)
        }
        await server.setHandler(for: CallTool.self) { call, context in
            do {
                return try await tools.call(call.name, call.arguments, host: context.httpRequest?.value(forHeader: "Host") ?? "localhost:8080",
                    isHere: context.httpRequest?.value(forHeader: sameComputerHeader) != nil)
            } catch let problem as Problem {
                return .error(problem.localizedDescription)
            } catch let error as MCPError {
                throw error
            } catch {
                report("The tool \(call.name) failed", error)
                return .error("CV Scout couldn't do this. Its log says more")
            }
        }
        // The same commands for harnesses that show a server's prompts in a menu. Not all do, so get_instructions is the way that always works.
        await server.setHandler(for: ListPrompts.self) { _, context in
            let commands = try store.instructions()
            // Claude Code would list them as /mcp__cv-scout__cv-find-jobs, next to /cv-find-jobs.
            if addCommands(context.httpRequest), context.httpRequest?.value(forHeader: "User-Agent")?.hasPrefix("claude-code/") == true {
                return .init(prompts: [])
            }
            return .init(prompts: commands.map { Prompt(name: Instructions.prefix + $0.name, description: $0.description, arguments: []) })
        }
        await server.setHandler(for: GetPrompt.self) { prompt, context in
            do {
                let text = try tools.instructions(prompt.name, isHere: context.httpRequest?.value(forHeader: sameComputerHeader) != nil)
                return .init(messages: [.user(.text(text))], description: try store.instructions(named: prompt.name).description)
            } catch let problem as Problem {
                throw MCPError.invalidParams(problem.localizedDescription)
            }
        }
        try await server.start(transport: transport)
        do {
            web = try await WebServer(
                store: store, transport: transport, guard: RequestGuard(allowedHosts: settings.allowedHosts),
                address: settings.isOpenToNetwork ? "0.0.0.0" : "127.0.0.1", port: settings.port)
        } catch {
            await server.stop()
            throw error
        }
    }

    public struct ToolDescription: Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let text: String
    }

    /// What agents can do, as they are told it.
    public static func tools(_ catalog: URL) throws -> [ToolDescription] {
        try Catalog(catalog).tools.map { .init(name: $0.name, text: $0.description ?? "") }
    }

    public func stop() async {
        await web.stop()
        await server.stop()
    }
}
