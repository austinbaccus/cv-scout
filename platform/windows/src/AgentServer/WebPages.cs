using System.Net;
using System.Text;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;

namespace CVScout.AgentServer;

/// <summary>Keeps other websites out. There is no password, so a page in the user's browser must not be able to reach this server.</summary>
internal sealed class RequestGuard(IEnumerable<string>? allowedHosts = null)
{
    private static readonly string[] homeNames = [".local", ".lan", ".home", ".home.arpa", ".internal"];
    private readonly HashSet<string> allowed = new(allowedHosts ?? [], StringComparer.OrdinalIgnoreCase);

    /// <summary>Why a request isn't allowed, or null.</summary>
    public string? Problem(string method, string host, string? origin)
    {
        if (!Allows(host)) return "This address isn't allowed. Add it to the allowed names in CV Scout's settings to use it.";
        if (origin is null || method is "GET" or "HEAD") return null;
        var address = origin.Split("://", 2).ElementAtOrDefault(1)?.Split('/')[0];
        return host.Equals(address, StringComparison.OrdinalIgnoreCase) ? null : "Requests from other websites aren't allowed.";
    }

    /// <summary>
    /// Whether a Host header is one that this computer or a home network would use. A web page elsewhere could point its own domain at this
    /// address.
    /// </summary>
    public bool Allows(string host)
    {
        if (NameIn(host) is not { Length: > 0 } name) return false;
        return IPAddress.TryParse(name, out _) || !name.Contains('.') || homeNames.Any(name.EndsWith) || allowed.Contains(name);
    }

    /// <summary>The name in "name:8080" or "[::1]:8080".</summary>
    private static string? NameIn(string host)
    {
        if (host.AsSpan().ContainsAny(@"/@?#\ ")) return null;
        if (host.StartsWith('[')) return host[1..].Split(']')[0];
        var parts = host.ToLowerInvariant().Split(':');
        return parts.Length > 2 ? null : parts[0] is [.. var name, '.'] ? name : parts[0];
    }
}

/// <summary>What the server gives out besides MCP: resumes, for agents that upload them with a browser, and the slash commands.</summary>
internal static class WebPages
{
    public const string ResumePath = "/api/resumes/";
    public const string CommandPath = "/api/commands/";

    public static void Map(IEndpointRouteBuilder web, Store store)
    {
        web.MapMethods("/api/health", reading, () => Results.Json(new { ok = true }));
        web.MapMethods($"{ResumePath}{{**name}}", reading, (string name) => Resume(store, name));
        web.MapMethods($"{CommandPath}{{name}}.md", reading, (string name) => Command(store, name));
        web.MapFallback(() => Detail("Not Found", StatusCodes.Status404NotFound));
    }

    private static readonly string[] reading = ["GET", "HEAD"];

    public static IResult Detail(string detail, int status) => Results.Json(new { detail }, statusCode: status);

    private static IResult Resume(Store store, string name)
    {
        try
        {
            var file = store.ResumeFile(name);
            // Always as a download, so nothing in a file can run as a page of this server.
            var type = Path.GetExtension(file).Equals(".pdf", StringComparison.OrdinalIgnoreCase) ? "application/pdf" : "application/octet-stream";
            return new Download(Results.File(File.ReadAllBytes(file), type, Path.GetFileName(file)));
        }
        catch (Exception error) when (error is Problem or IOException or UnauthorizedAccessException)
        {
            return Detail("No such resume", StatusCodes.Status404NotFound);
        }
    }

    private sealed class Download(IResult file) : IResult
    {
        public Task ExecuteAsync(HttpContext context)
        {
            context.Response.Headers.XContentTypeOptions = "nosniff";
            return file.ExecuteAsync(context);
        }
    }

    private static IResult Command(Store store, string name)
    {
        try
        {
            return Results.Text(CommandSkill.Text(store.Instructions(name), store.BlockedEmailTools()), "text/markdown", Encoding.UTF8);
        }
        catch (Problem)
        {
            return Detail("No such command", StatusCodes.Status404NotFound);
        }
    }
}
