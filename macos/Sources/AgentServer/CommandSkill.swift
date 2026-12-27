import CVScoutCore
import Foundation

/// A command as a skill file for Claude Code, which makes it a slash command there, such as /cv-rate-jobs.
///
/// Claude Code puts the server's name in front of a server's own prompts, and not in front of these. They are added when an agent connects.
public enum CommandSkill {
    static let path = "/api/commands/"

    /// Saves all of them, for a terminal.
    public static func installer(_ commands: [String], server: String) -> String {
        let names = commands.joined(separator: ",")
        return ##"curl -fsS --create-dirs -o "$HOME/.claude/skills/\##(Instructions.prefix)#1/SKILL.md" "\##(server)\##(path)\##(Instructions.prefix){\##(names)}.md""##
    }

    /// Saves every command in Claude Code's own folder, and says whether they are there now. Files that exist stay as they are.
    static func add(_ commands: [Instructions], to claude: URL) throws -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: claude.path) else { return false }
        for command in commands {
            let folder = claude.appending(path: "skills/\(Instructions.prefix)\(command.name)")
            let file = folder.appending(path: "SKILL.md")
            if files.fileExists(atPath: file.path) { continue }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text(command).utf8).write(to: file, options: .atomic)
        }
        return true
    }

    /// It only points to the instructions, so it stays right when they change.
    static func text(_ command: Instructions) -> String {
        let description = wording("CV Scout: " + command.description).replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        return """
            ---
            name: \(Instructions.prefix)\(command.name)
            description: "\(description)"
            ---

            Call `get_instructions("\(command.name)")` on the `cv-scout` MCP server and follow what it returns. The server may be connected under its old name, `career-blops`.

            If you can't reach it, tell the user to open the CV Scout app and check the connection with `/mcp`, and stop.

            """
    }
}
