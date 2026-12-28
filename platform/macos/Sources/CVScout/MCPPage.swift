import AgentServer
import CVScoutCore
import SwiftUI

/// How to connect an agent, and what to tell it.
struct MCPPage: View {
    let store: Store
    @Environment(AppModel.self) private var model
    @State private var harness = Harness.claudeCode
    @State private var commands: [Instructions] = []
    @State private var tools: [AgentServer.ToolDescription] = []
    @State private var missing = Live<[PersonalDocument]>()
    @State private var reading = Action()

    var body: some View {
        let address = ServerSettings.address
        Form {
            if case .failed(let problem) = model.server { ProblemText(text: problem) }
            part("Server Address") {
                Copyable(text: address, label: "address")
                Text(
                    ServerSettings.current.isOpenToNetwork
                        ? "Works from any computer on your network. The setup below already uses this address."
                        : "This address only works on this Mac. To connect from another computer, allow it in the settings first."
                ).note()
            }
            part("Connect") {
                Choices("Harness", $harness, Harness.allCases.map { ($0, $0.name) }).pickerStyle(.segmented).labelsHidden()
                Group {
                    ForEach(Array(harness.steps(address, commands: commands.map(\.name)).enumerated()), id: \.offset) { n, step in
                        numbered(n + 1, step.text, code: step.code, label: step.label)
                    }
                }
                .id(harness)
                if let note = harness.note { Banner(note) }
                if let guide = harness.guide { OutsideButton("Official Guide", guide) }
            }
            part("Set Up") {
                Text(
                    missing.value?.isEmpty == true
                        ? "You’ve done this. Paste it into your agent again to change your experience, form answers or the jobs you want."
                        : "Do this once you’re connected. Have your resumes ready, all of them. Paste this into your agent, and it asks about your experience, your answers for application forms, and the jobs you want."
                )
                Copyable(text: setUpPrompt, label: "set-up prompt")
            }
            part("Run a Step") {
                Text(
                    "Paste one of these into any harness you connected, or use it as the prompt of a scheduled task. The instructions come from this server."
                )
                if let problem = reading.problem { ProblemText(text: problem) }
                ForEach(Array(commands.filter { $0.name != "set-up" }.enumerated()), id: \.element.id) { n, command in
                    numbered(
                        n + 1, command.description,
                        code: #"Call get_instructions("\#(command.name)") on the cv-scout MCP server and follow what it returns."#,
                        label: "prompt for \(command.name)")
                }
                Text(
                    "Run them in this order. A step with nothing to do just ends. Schedule them on a computer in your network that stays awake, because cloud agents can’t reach this server. Run each one by hand first and allow the tools it asks for, or later runs will stall."
                ).note()
            }
            part("Try It") {
                Copyable(text: "Use cv-scout to show my job search stats and the three best jobs to apply to.", label: "prompt")
            }
            part("What Agents Can Do Here") {
                Text("Agents can only send applications you approved under Applications, “To Send”.").note()
                ForEach(tools) { tool in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tool.name).font(.body.monospaced())
                        Text(tool.text).note()
                    }
                    .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            if let found = await reading.run({ [store] in (try store.instructions(), try AgentServer.tools(DataFolder.catalog)) }) { (commands, tools) = found }
        }
        .task { await missing.follow(store) { db in try store.missingDocuments(db) } }
    }

    private func part(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        Section(title) { content() }
    }

    private func numbered(_ n: Int, _ text: String, code: String?, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n).").foregroundStyle(.secondary).monospacedDigit()
            VStack(alignment: .leading, spacing: 8) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                if let code { Copyable(text: code, label: label) }
            }
        }
    }
}

/// The programs that agents run in, and how each one is connected.
private enum Harness: CaseIterable {
    case claudeCode, codex, claudeDesktop, antigravity, local

    struct Step {
        let text: String
        var code: String?
        var label = ""
    }

    /// The browser that finding and applying need. Full paths, so an agent can upload the resume it just downloaded.
    /// It has a browser of its own, and types the passwords in this file without showing them to the agent. The version is fixed, because
    /// passwords depend on it.
    private static let browserPackage = "@playwright/mcp@0.0.88"
    private static let browserOptions = ["--isolated", "--file-paths=absolute", "--browser", "chromium", "--secrets"]
    private static let passwords = DataFolder.url.appending(path: "site-passwords.env").path
    private static let browser = "npx -y \(browserPackage) \(browserOptions.joined(separator: " ")) \"\(passwords)\""
    private static let browserNote = "Add a browser too, for finding jobs and applying. It saves and uploads your resume without asking you where, and fills in the passwords of accounts that agents make. On another computer, leave out --secrets and the path after it."
    private static let install = Step(
        text: "Run this once in a terminal. It downloads that browser, which is separate from yours. Then restart the app that your agent runs in.",
        code: "npx -y \(browserPackage) install-browser chromium", label: "browser download")

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .claudeDesktop: "Claude Desktop"
        case .antigravity: "Antigravity"
        case .local: "Local harness"
        }
    }

    /// A config file with this server and the browser.
    private static func config(_ server: String) -> String {
        let args = (["-y", browserPackage] + browserOptions + [passwords]).map { "\"\($0)\"" }.joined(separator: ", ")
        return """
        {
          "mcpServers": {
            "cv-scout": \(server),
            "playwright": {
              "command": "npx",
              "args": [\(args)]
            }
          }
        }
        """
    }

    func steps(_ address: String, commands: [String]) -> [Step] {
        switch self {
        case .claudeCode:
            [
                Step(
                    text: "Run this once in a terminal. It connects Claude Code everywhere, also in the Code tab of the Claude Desktop app.",
                    code: "claude mcp add --transport http --scope user cv-scout \(address)", label: "command"),
                Step(
                    text: Self.browserNote + " If you already had one, run claude mcp remove --scope user playwright first.",
                    code: "claude mcp add --scope user playwright -- \(Self.browser)", label: "browser command"),
                Self.install,
                Step(
                    text: "Start a new session and type /cv. It lists eight commands, such as /cv-find-jobs, which CV Scout adds when Claude Code connects. If they aren’t there, check the connection with /mcp."),
                Step(text: "Run /cv-set-up once, so it knows what you want. After that, /cv-find-jobs starts finding jobs."),
            ]
                + (ServerSettings.current.isOpenToNetwork
                    ? [
                        Step(
                            text: "Only if Claude Code is on another computer: run this there too, because CV Scout can only add the commands on this Mac.",
                            code: CommandSkill.installer(commands, server: String(address.dropLast("/mcp".count))), label: "slash commands")
                    ] : [])
        case .codex:
            [
                Step(text: "Run this once in a terminal.", code: "codex mcp add cv-scout --url \(address)", label: "command"),
                Step(text: "Or add it to ~/.codex/config.toml yourself.", code: "[mcp_servers.cv-scout]\nurl = \"\(address)\"", label: "config"),
                Step(text: Self.browserNote, code: "codex mcp add playwright -- \(Self.browser)", label: "browser command"),
                Self.install,
                Step(text: "Check it with codex mcp list. No login is needed."),
            ]
        case .claudeDesktop:
            [
                Step(
                    text: "Install Node.js from nodejs.org if you don’t have it. Claude Desktop only starts local programs, so the small mcp-remote package passes messages on to this server."),
                Step(
                    text: "Open Settings. Under Desktop app, choose Extensions. Under Local MCP servers, press Edit config, and add this to the file. If it already has an mcpServers section, add only the two parts inside it, in place of an older playwright one. The second one is a browser, which finding jobs and applying need.",
                    code: Self.config(#"{ "command": "npx", "args": ["-y", "mcp-remote", "\#(address)", "--allow-http"] }"#), label: "config"),
                Self.install,
                Step(text: "Quit Claude Desktop completely and open it again. In its Code tab, type /cv to see eight commands, such as /cv-find-jobs. Run /cv-set-up first."),
            ]
        case .antigravity:
            [
                Step(text: "Open ~/.gemini/config/mcp_config.json. In the editor, it’s under “…” in the agent panel, MCP Servers, Manage MCP Servers, View raw config."),
                Step(
                    text: "Add this and save. The second part is a browser, which finding jobs and applying need.",
                    code: Self.config(#"{ "serverUrl": "\#(address)" }"#), label: "config"),
                Self.install,
                Step(text: "Refresh the list under Manage MCP Servers."),
            ]
        case .local:
            [
                Step(
                    text: "OpenCode: run these once. It works with local models from Ollama, llama.cpp and others. The second one adds a browser, which finding jobs and applying need.",
                    code: "opencode mcp add cv-scout --global --url \(address)\nopencode mcp add playwright --global -- \(Self.browser)", label: "OpenCode commands"),
                Self.install,
                Step(
                    text: "LM Studio: in the Program tab, choose Install, Edit mcp.json, and add this.", code: Self.config(#"{ "url": "\#(address)" }"#),
                    label: "LM Studio config"),
                Step(
                    text: "Your own code: the official Python package (pip install \"mcp>=2.4\") connects like this.",
                    code: """
                        import asyncio
                        from mcp.client import Client

                        async def main():
                            async with Client("\(address)") as client:
                                print(await client.call_tool("get_stats", {}))

                        asyncio.run(main())
                        """, label: "Python example"),
                Step(
                    text: "Anything else needs the address above, the Streamable HTTP transport, and no login. A harness that only starts local programs can use the mcp-remote setup from the Claude Desktop tab."),
            ]
        }
    }

    var note: String? {
        switch self {
        case .claudeCode: "If the terminal says it can’t find claude, you only have the desktop app. Use the Claude Desktop tab above instead."
        case .codex: "In the app or the editor extension, use Settings, MCP servers, Add server, and choose Streamable HTTP."
        case .claudeDesktop: "Don’t use “Add custom connector”. Those connect from Anthropic’s cloud, which can’t reach your network."
        case .antigravity: "For a single project, put the same text in .agents/mcp_config.json in its folder."
        case .local: "Pick a model that is good at calling tools, with a context of at least 32,000 tokens. Job descriptions are long."
        }
    }

    var guide: String? {
        switch self {
        case .claudeCode: "https://code.claude.com/docs/en/mcp"
        case .codex: "https://learn.chatgpt.com/docs/extend/mcp"
        case .claudeDesktop: "https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp"
        case .antigravity: "https://antigravity.google/docs/mcp"
        case .local: nil
        }
    }
}
