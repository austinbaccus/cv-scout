using System.Text.Json;
using ModelContextProtocol;
using ModelContextProtocol.Protocol;

namespace CVScout.AgentServer;

/// <summary>
/// What agents are told: the tools with their arguments, and what the server is for.
///
/// It comes from <c>shared/mcp.json</c>, which is made from the portable version's server, so an agent finds the same in both.
/// </summary>
internal sealed class Catalog
{
    private sealed record Content(string Instructions, Tool[] Tools);

    public Catalog(string file)
    {
        var content = JsonSerializer.Deserialize<Content>(Wording(File.ReadAllText(file)), new JsonSerializerOptions(McpJsonUtilities.DefaultOptions))!;
        (Instructions, Tools) = (content.Instructions, content.Tools);
    }

    public string Instructions { get; }
    public IReadOnlyList<Tool> Tools { get; }

    /// <summary>The portable version is a website, and this isn't.</summary>
    public static string Wording(string text) =>
        text.Replace("the website's", "CV Scout's").Replace("on the website", "in CV Scout").Replace("the website", "CV Scout").Replace("The website", "CV Scout");
}
