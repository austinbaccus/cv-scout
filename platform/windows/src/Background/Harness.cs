namespace CVScout.Background;

/// <param name="Code">What to paste somewhere.</param>
/// <param name="Label">What that is, for screen readers.</param>
public sealed record ConnectStep(string Text, string? Code = null, string Label = "");

/// <summary>A program that agents run in, and how it's connected.</summary>
public sealed record Harness(string Name, Items<ConnectStep> Steps, string Note, string? Guide = null)
{
    /// <summary>
    /// The browser that finding and applying need. Full paths, so an agent can upload the resume it just downloaded. On Windows, npx is a
    /// script, which only cmd can start. It has a browser of its own, and types the passwords in a file without showing them to the agent.
    /// The version is fixed, because passwords depend on it.
    /// </summary>
    private const string BrowserPackage = "@playwright/mcp@0.0.88";
    private const string BrowserNote = "Add a browser too, for finding jobs and applying. It needs Node.js from nodejs.org. It saves and uploads your resume without asking you where, and fills in the passwords of accounts that agents make. On another computer, leave out --secrets and the path after it.";
    private static readonly Items<string> browserOptions = ["--isolated", "--file-paths=absolute", "--browser", "chromium", "--secrets"];
    private static readonly ConnectStep install = new(
        "Run this once in a terminal. It downloads that browser, which is separate from yours. Then restart the app that your agent runs in.",
        $"cmd /c npx -y {BrowserPackage} install-browser chromium", "browser download");

    /// <param name="passwords">The file with the passwords for job sites.</param>
    public static Items<Harness> All(AppSettings settings, IEnumerable<string> commands, string passwords)
    {
        var browser = $"cmd /c npx -y {BrowserPackage} {string.Join(' ', browserOptions)} \"{passwords}\"";
        string Config(string server) => HarnessConfig(server, passwords);
        var address = settings.Address;
        Items<ConnectStep> elsewhere = settings.IsOpenToNetwork
            ?
            [
                new("Only if Claude Code is on another Windows computer: run this there too, in PowerShell, because CV Scout can only add the commands on this computer.",
                    CommandSkill.WindowsInstaller(commands, settings.Site), "slash commands for Windows"),
                new("The same for a Mac or Linux.", CommandSkill.UnixInstaller(commands, settings.Site), "slash commands for a Mac or Linux"),
            ] : [];
        return
        [
            new("Claude Code",
                [
                    new("Run this once in a terminal, such as PowerShell. It connects Claude Code everywhere, also in the Code tab of the Claude Desktop app.",
                        $"claude mcp add --transport http --scope user cv-scout {address}", "command"),
                    new(BrowserNote + " If you already had one, run claude mcp remove --scope user playwright first.", $"claude mcp add --scope user playwright -- {browser}", "browser command"),
                    install,
                    new("Start a new session and type /cv. It lists eight commands, such as /cv-find-jobs, which CV Scout adds when Claude Code connects. If they aren’t there, check the connection with /mcp."),
                    new("Run /cv-set-up once, so it knows what you want. After that, /cv-find-jobs starts finding jobs."),
                    .. elsewhere,
                ],
                "If the terminal says it doesn’t know claude, you only have the desktop app. Use the Claude Desktop tab above instead.",
                "https://code.claude.com/docs/en/mcp"),
            new("Codex",
                [
                    new("Run this once in a terminal, such as PowerShell.", $"codex mcp add cv-scout --url {address}", "command"),
                    new(@"Or add it to .codex\config.toml in your user folder yourself.", $"[mcp_servers.cv-scout]\nurl = \"{address}\"", "config"),
                    new(BrowserNote, $"codex mcp add playwright -- {browser}", "browser command"),
                    install,
                    new("Check it with codex mcp list. No login is needed."),
                ],
                "In the app or the editor extension, use Settings, MCP servers, Add server, and choose Streamable HTTP.",
                "https://learn.chatgpt.com/docs/extend/mcp"),
            new("Claude Desktop",
                [
                    new("Install Node.js from nodejs.org if you don’t have it. Claude Desktop only starts local programs, so the small mcp-remote package passes messages on to this server."),
                    new("Open Settings. Under Desktop app, choose Extensions. Under Local MCP servers, press Edit config, and add this to the file. If it already has an mcpServers section, add only the two parts inside it, in place of an older playwright one. The second one is a browser, which finding jobs and applying need.",
                        Config($$"""{ "command": "cmd", "args": ["/c", "npx", "-y", "mcp-remote", "{{address}}", "--allow-http"] }"""), "config"),
                    install,
                    new("Quit Claude Desktop completely, with a right click on its icon in the taskbar’s corner, and open it again. In its Code tab, type /cv to see eight commands, such as /cv-find-jobs. Run /cv-set-up first."),
                ],
                "Don’t use “Add custom connector”. Those connect from Anthropic’s cloud, which can’t reach your network.",
                "https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp"),
            new("Antigravity",
                [
                    new(@"Open .gemini\config\mcp_config.json in your user folder. In the editor, it’s under “…” in the agent panel, MCP Servers, Manage MCP Servers, View raw config."),
                    new("Add this and save. The second part is a browser, which finding jobs and applying need.",
                        Config($$"""{ "serverUrl": "{{address}}" }"""), "config"),
                    install,
                    new("Refresh the list under Manage MCP Servers."),
                ],
                @"For a single project, put the same text in .agents\mcp_config.json in its folder.",
                "https://antigravity.google/docs/mcp"),
            new("Local harness",
                [
                    new("OpenCode: run these once. It works with local models from Ollama, llama.cpp and others. The second one adds a browser, which finding jobs and applying need.",
                        $"opencode mcp add cv-scout --global --url {address}\nopencode mcp add playwright --global -- {browser}", "OpenCode commands"),
                    install,
                    new("LM Studio: in the Program tab, choose Install, Edit mcp.json, and add this.", Config($$"""{ "url": "{{address}}" }"""), "LM Studio config"),
                    new("Your own code: the official Python package (pip install \"mcp>=2.4\") connects like this.",
                        $$"""
                        import asyncio
                        from mcp.client import Client

                        async def main():
                            async with Client("{{address}}") as client:
                                print(await client.call_tool("get_stats", {}))

                        asyncio.run(main())
                        """, "Python example"),
                    new("Anything else needs the address above, the Streamable HTTP transport, and no login. A harness that only starts local programs can use the mcp-remote setup from the Claude Desktop tab."),
                ],
                "Pick a model that is good at calling tools, with a context of at least 32,000 tokens. Job descriptions are long."),
        ];
    }

    /// <summary>A config file with this server and the browser.</summary>
    private static string HarnessConfig(string server, string passwords)
    {
        string[] arguments = ["/c", "npx", "-y", BrowserPackage, .. browserOptions, passwords.Replace(@"\", @"\\", StringComparison.Ordinal)];
        return $$"""
        {
          "mcpServers": {
            "cv-scout": {{server}},
            "playwright": {
              "command": "cmd",
              "args": [{{string.Join(", ", arguments.Select(argument => $"\"{argument}\""))}}]
            }
          }
        }
        """;
    }
}
