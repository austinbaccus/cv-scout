namespace CVScout.AgentServer;

/// <summary>
/// A command as a skill file for Claude Code, which makes it a slash command there, such as /cv-rate-jobs.
///
/// Claude Code puts the server's name in front of a server's own prompts, and not in front of these. They are added when an agent connects.
/// </summary>
public static class CommandSkill
{
    /// <summary>Saves all of them on another computer, from PowerShell.</summary>
    public static string WindowsInstaller(IEnumerable<string> commands, string server) =>
        $"{string.Join(',', commands.Select(name => $"'{name}'"))} | % {{ $d = \"$HOME\\.claude\\skills\\{Instructions.Prefix}$_\"; mkdir $d -Force > $null;"
            + $" irm \"{server}{WebPages.CommandPath}{Instructions.Prefix}$_.md\" -OutFile \"$d\\SKILL.md\" }}";

    /// <summary>The same for a terminal on a Mac or Linux.</summary>
    public static string UnixInstaller(IEnumerable<string> commands, string server) =>
        $"curl -fsS --create-dirs -o \"$HOME/.claude/skills/{Instructions.Prefix}#1/SKILL.md\""
            + $" \"{server}{WebPages.CommandPath}{Instructions.Prefix}{{{string.Join(',', commands)}}}.md\"";

    /// <summary>Saves every command in Claude Code's own folder, and says whether they are there now. Files that exist stay as they are.</summary>
    internal static bool Add(IEnumerable<Instructions> commands, string claude)
    {
        if (!Directory.Exists(claude)) return false;
        foreach (var command in commands)
        {
            var folder = Path.Combine(claude, "skills", Instructions.Prefix + command.Name);
            var file = Path.Combine(folder, "SKILL.md");
            if (File.Exists(file)) continue;
            Directory.CreateDirectory(folder);
            Store.WriteWhole(file, stream => stream.Write(System.Text.Encoding.UTF8.GetBytes(Text(command))));
        }
        return true;
    }

    /// <summary>It only points to the instructions, so it stays right when they change.</summary>
    internal static string Text(Instructions command) =>
        $"""
        ---
        name: {Instructions.Prefix}{command.Name}
        description: "{Catalog.Wording($"CV Scout: {command.Description}").Replace(@"\", @"\\").Replace("\"", "\\\"")}"
        ---

        Call `get_instructions("{command.Name}")` on the `cv-scout` MCP server and follow what it returns. The server may be connected under its old name, `career-blops`.

        If you can't reach it, tell the user to open the CV Scout app and check the connection with `/mcp`, and stop.

        """.ReplaceLineEndings("\n");
}
