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

    /// Saves every command in Claude Code's own folder, and says whether they are there now. Files that the user changed stay as they are.
    static func add(_ commands: [Instructions], blocked: [String], to claude: URL) throws -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: claude.path) else { return false }
        for command in commands {
            let folder = claude.appending(path: "skills/\(Instructions.prefix)\(command.name)")
            let file = folder.appending(path: "SKILL.md")
            let new = text(command, blocked: blocked)
            if files.fileExists(atPath: file.path) {
                let old = try String(contentsOf: file, encoding: .utf8)
                if old == new || unchanging(old) != unchanging(new) { continue }
            }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(new.utf8).write(to: file, options: .atomic)
        }
        return true
    }

    /// The lines that are the same in every version of CV Scout. A file where they differ is the user's own.
    private static func unchanging(_ text: String) -> [Substring] {
        text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("description: \"CV Scout: ") && !$0.hasPrefix("disallowed-tools: \"mcp__") }
    }

    /// It only points to the instructions, so it stays right when they change.
    ///
    /// - Parameter blocked: Tools that Claude Code takes away while the command runs.
    static func text(_ command: Instructions, blocked: [String]) -> String {
        let description = wording("CV Scout: " + command.description).replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        return """
            ---
            name: \(Instructions.prefix)\(command.name)
            description: "\(description)"
            disallowed-tools: "\(blocked.joined(separator: ", "))"
            ---

            Call `get_instructions("\(command.name)")` on the `cv-scout` MCP server and follow what it returns. The server may be connected under its old name, `career-blops`.

            If you can't reach it, tell the user to open the CV Scout app and check the connection with `/mcp`, and stop.

            """
    }
}
