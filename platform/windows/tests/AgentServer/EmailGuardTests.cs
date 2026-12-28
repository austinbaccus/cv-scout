using System.Text.RegularExpressions;
using CVScout.AgentServer;

namespace CVScout.Tests.AgentServer;

public sealed class EmailGuardTests : IDisposable
{
    private readonly Installation installation = new();
    private readonly string claude;
    private readonly string file;
    private readonly EmailGuard guard;

    public EmailGuardTests()
    {
        claude = Directory.CreateDirectory(Path.Combine(installation.Folder, "claude")).FullName;
        file = Path.Combine(claude, "settings.json");
        guard = new(installation.Store, claude);
    }

    public void Dispose() => installation.Dispose();

    [Fact]
    public void ItAddsItsRulesAndTakesThemOutAgain()
    {
        var before = """
            {
              "zebra": 1.50,
              "env": {
                "A": "\"{[,]}\" \\",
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

            """.ReplaceLineEndings("\n");
        File.WriteAllText(file, before);
        Assert.False(guard.IsOn);
        guard.Turn(true);
        Assert.True(guard.IsOn);
        var after = File.ReadAllText(file);
        guard.Turn(true);
        Assert.Equal(after, File.ReadAllText(file));
        Assert.Contains("\"Bash(rm *)\",\n      \"mcp__*mail*__*send*\"", after);
        // One rule that's missing is enough to say so.
        File.WriteAllText(file, after.Replace("      \"mcp__*-*-*-*-*__reply\",\n", ""));
        Assert.False(guard.IsOn);
        guard.Turn(false);
        Assert.Equal(before, File.ReadAllText(file));
    }

    [Fact]
    public void ItStartsAFileAndLeavesNothingBehind()
    {
        Assert.False(guard.IsOn);
        guard.Turn(true);
        Assert.True(guard.IsOn);
        guard.Turn(false);
        Assert.Equal("{}\n", File.ReadAllText(file));
    }

    [Theory]
    [InlineData("""{"a": 1""")]
    [InlineData("[]")]
    [InlineData("""{"a": 1, "a": 2}""")]
    [InlineData("""{"permissions": []}""")]
    [InlineData("""{"permissions": {"deny": "Bash"}}""")]
    public void ItLeavesAFileAloneThatItCantRead(string text)
    {
        File.WriteAllText(file, text);
        Assert.Throws<Problem>(() => guard.IsOn);
        Assert.Throws<Problem>(() => guard.Turn(true));
        Assert.Equal(text, File.ReadAllText(file));
    }

    [Fact]
    public void ItDoesNothingWithoutClaudeCode()
    {
        var missing = new EmailGuard(installation.Store, Path.Combine(claude, "missing"));
        Assert.False(missing.IsPossible);
        Assert.Throws<Problem>(() => missing.Turn(true));
    }

    /// <summary>The names that the Gmail connector has in the terminal and in Claude Desktop. The Mac's tests go through all of its tools.</summary>
    [Theory]
    [InlineData("claude_ai_Gmail")]
    [InlineData("00f86eb0-3a3c-4c27-acda-6f24a36b05d7")]
    public void TheRulesBlockSendingAndNotReading(string server)
    {
        var rules = installation.Store.BlockedEmailTools().Select(rule => new Regex($"^{Regex.Escape(rule).Replace(@"\*", ".*")}$")).ToList();
        bool IsBlocked(string tool) => rules.Any(rule => rule.IsMatch($"mcp__{server}__{tool}"));
        Assert.All(["send_message", "reply", "forward", "create_draft", "trash_thread", "label_message"], tool => Assert.True(IsBlocked(tool), tool));
        Assert.All(["search_threads", "get_thread", "get_message", "list_drafts", "list_labels"], tool => Assert.False(IsBlocked(tool), tool));
    }
}
