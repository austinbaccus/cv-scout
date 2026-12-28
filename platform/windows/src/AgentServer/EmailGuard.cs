using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace CVScout.AgentServer;

/// <summary>
/// Rules in Claude Code's settings that take away the tools that send or change email. Reading keeps working.
///
/// Claude Code never offers a denied tool to an agent, whatever the agent was told, also with permission prompts turned off. The Code tab of
/// Claude Desktop follows the same settings.
/// </summary>
/// <param name="claude">Claude Code's own folder.</param>
public sealed class EmailGuard(Store store, string claude)
{
    private static readonly JsonSerializerOptions readable = new() { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    private readonly Items<string> rules = store.BlockedEmailTools();

    /// <summary>Whether Claude Code has ever run here.</summary>
    public bool IsPossible => Directory.Exists(claude);

    /// <summary>Whether all the rules are there.</summary>
    public bool IsOn => Texts(Denied(Read())).ToHashSet().IsSupersetOf(rules);

    /// <summary>Adds the rules or takes them out, and leaves every other setting as it is.</summary>
    public void Turn(bool on)
    {
        if (!IsPossible) throw new Problem("Claude Code hasn't been used on this computer yet");
        var settings = Read();
        var denied = Denied(settings) ?? [];
        if (on)
        {
            foreach (var rule in rules.Except(Texts(denied)).ToList()) denied.Add((JsonNode)rule);
        }
        else
        {
            foreach (var rule in denied.Where(rule => Text(rule) is { } text && rules.Contains(text)).ToList()) denied.Remove(rule);
        }

        var permissions = settings["permissions"] as JsonObject ?? [];
        if (denied.Count == 0) permissions.Remove("deny");
        else if (denied.Parent is null) permissions["deny"] = denied;
        if (permissions.Count == 0) settings.Remove("permissions");
        else if (permissions.Parent is null) settings["permissions"] = permissions;
        Store.WriteWhole(Place, file => file.Write(Encoding.UTF8.GetBytes(settings.ToJsonString(readable).ReplaceLineEndings("\n") + "\n")));
    }

    /// <summary>Some people keep the file elsewhere, with a link to it here.</summary>
    private string Place
    {
        get
        {
            var file = new FileInfo(Path.Combine(claude, "settings.json"));
            return (file.LinkTarget is null ? file : file.ResolveLinkTarget(returnFinalTarget: true)!).FullName;
        }
    }

    private static Problem Unreadable =>
        new(@"Claude Code's settings file can't be read, so nothing was changed. Check .claude\settings.json in your user folder for a typing mistake");

    private JsonObject Read()
    {
        if (!File.Exists(Place)) return [];
        var text = File.ReadAllText(Place);
        if (string.IsNullOrWhiteSpace(text)) return [];
        try
        {
            var settings = JsonNode.Parse(text) as JsonObject ?? throw Unreadable;
            // A name that is there twice only shows when it's looked up.
            _ = settings.Count;
            return settings;
        }
        catch (Exception error) when (error is JsonException or ArgumentException)
        {
            throw Unreadable;
        }
    }

    private static JsonArray? Denied(JsonObject settings)
    {
        if (settings["permissions"] is not { } permissions) return null;
        if (permissions is not JsonObject fields) throw Unreadable;
        return fields["deny"] is not { } denied ? null : denied as JsonArray ?? throw Unreadable;
    }

    private static string? Text(JsonNode? rule) => rule?.GetValueKind() == JsonValueKind.String ? rule.GetValue<string>() : null;

    private static IEnumerable<string> Texts(JsonArray? denied) => (denied ?? []).Select(Text).OfType<string>();
}
