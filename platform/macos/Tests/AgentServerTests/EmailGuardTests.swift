import CVScoutCore
import Foundation
import Testing

@testable import AgentServer

private let repository = URL(filePath: #filePath).appending(path: "../../../../..").standardizedFileURL

@Suite final class EmailGuardTests {
    private let claude = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let store: Store
    private let emailGuard: EmailGuard
    private var file: URL { claude.appending(path: "settings.json") }

    init() throws {
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        store = try newStore().0
        emailGuard = try EmailGuard(store: store, claude: claude)
    }

    deinit { try? FileManager.default.removeItem(at: claude) }

    private func write(_ text: String) throws { try text.write(to: file, atomically: true, encoding: .utf8) }
    private func read() throws -> String { try String(contentsOf: file, encoding: .utf8) }

    @Test func itAddsItsRulesAndTakesThemOutAgain() throws {
        let before = #"""
            {
              "zebra": 1.50,
              "env": {
                "A": "caf\u00e9 \"{[,]}\" \\",
                "B": "é"
              },
              "permissions": {
                "defaultMode": "plan",
                "deny": [
                  "Bash(rm *)"
                ],
                "allow": []
              },
              "a": [
                {},
                null,
                -1e3
              ]
            }

            """#
        try write(before)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try !emailGuard.isOn())
        try emailGuard.turn(on: true)
        #expect(try emailGuard.isOn())
        let after = try read()
        try emailGuard.turn(on: true)
        #expect(try read() == after)
        #expect(after.contains(#""Bash(rm *)",\#n      "mcp__*mail*__*send*""#) && after.contains("1.50"))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        // One rule that's missing is enough to say so.
        try write(after.replacing(#"      "mcp__*-*-*-*-*__reply",\#n"#, with: ""))
        #expect(try !emailGuard.isOn())
        try emailGuard.turn(on: false)
        #expect(try read() == before)
    }

    @Test func itStartsAFileAndLeavesNothingBehind() throws {
        #expect(try !emailGuard.isOn())
        try emailGuard.turn(on: true)
        #expect(try emailGuard.isOn())
        try emailGuard.turn(on: false)
        #expect(try read() == "{}\n")
    }

    @Test func itChangesTheFileThatALinkLeadsTo() throws {
        let real = claude.appending(path: "real.json")
        try #"{"model":"opus"}"#.write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        try emailGuard.turn(on: true)
        #expect(try String(contentsOf: real, encoding: .utf8).contains("mcp__"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path).hasSuffix("real.json"))
    }

    @Test(arguments: [#"{"a": 1"#, "[]", #"{"permissions": []}"#, #"{"permissions": {"deny": "Bash"}}"#])
    func itLeavesAFileAloneThatItCantRead(text: String) throws {
        try write(text)
        #expect(throws: Problem.self) { try self.emailGuard.isOn() }
        #expect(throws: Problem.self) { try self.emailGuard.turn(on: true) }
        #expect(try read() == text)
    }

    @Test func itDoesNothingWithoutClaudeCode() throws {
        let missing = try EmailGuard(store: store, claude: claude.appending(path: "missing"))
        #expect(!missing.isPossible)
        #expect(throws: Problem.self) { try missing.turn(on: true) }
    }

    /// The tools of the Gmail connector on 2026-12-28, under its name in the terminal and in Claude Desktop.
    @Test func theRulesBlockWhatChangesEmailAndNothingElse() throws {
        let rules = try store.blockedEmailTools().map { rule in
            try Regex(rule.split(separator: "*", omittingEmptySubsequences: false).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: ".*"))
        }
        func isBlocked(_ tool: String) -> Bool { rules.contains { tool.wholeMatch(of: $0) != nil } }
        let changing = [
            "send_message", "reply", "forward", "create_draft", "update_draft", "delete_draft", "trash_message", "trash_thread", "untrash_message",
            "untrash_thread", "mark_message_spam", "mark_thread_spam", "unmark_message_spam", "unmark_thread_spam", "label_message", "label_thread",
            "unlabel_message", "unlabel_thread", "update_message_labels", "apply_sensitive_message_label", "apply_sensitive_thread_label",
            "create_label", "update_label", "delete_label",
        ]
        let reading = ["search_threads", "get_thread", "get_message", "get_draft", "list_drafts", "list_labels", "download_gmail_attachment"]
        for server in ["claude_ai_Gmail", "Gmail", "00f86eb0-3a3c-4c27-acda-6f24a36b05d7"] {
            for tool in changing { #expect(isBlocked("mcp__\(server)__\(tool)"), "\(server) \(tool)") }
            for tool in reading { #expect(!isBlocked("mcp__\(server)__\(tool)"), "\(server) \(tool)") }
        }
        for tool in ["mcp__cv-scout__update_application", "mcp__cv-scout__save_resume", "mcp__playwright__browser_click", "mcp__claude_ai_Slack__slack_send_message"] {
            #expect(!isBlocked(tool), "\(tool)")
        }
    }
}
