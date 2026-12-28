using System.Collections.Concurrent;
using System.Text.RegularExpressions;

namespace CVScout.Core;

/// <summary>Whether a stranger can open a link to one of the user's repositories. A private one looks like a missing page to them.</summary>
/// <param name="status">Gives the HTTP status of a page, asked for without signing in.</param>
public sealed class LinkChecker(Func<Uri, Task<int>>? status = null)
{
    private static readonly TimeSpan remembered = TimeSpan.FromMinutes(10);
    private static readonly Regex link = Pattern.Loose(@"(?:^|[^\w.\-])(?:https?:\/\/)?(?:www\.)?github\.com\/([\w\-]+\/[\w.\-]*[\w\-])");

    // No cookies or saved sign-in, so the answer is what an employer would get.
    private static readonly HttpClient web = new(new SocketsHttpHandler { UseCookies = false }) { Timeout = TimeSpan.FromSeconds(10) };

    private readonly Func<Uri, Task<int>> status = status ?? Ask;
    private readonly ConcurrentDictionary<string, (long At, bool IsPublic)> seen = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>The GitHub repositories a text links to, as "owner/name".</summary>
    internal static Items<string> Repositories(string text) =>
        link.Matches(text).Select(match => match.Groups[1].Value)
            .Select(name => name.EndsWith(".git", StringComparison.OrdinalIgnoreCase) ? name[..^4] : name).Distinct().ToItems();

    /// <summary>The repositories in a text that an employer can't open.</summary>
    public async Task<Items<string>> HiddenRepositories(string text)
    {
        var hidden = new List<string>();
        foreach (var name in Repositories(text))
            if (!await IsPublic(name).ConfigureAwait(false)) hidden.Add(name);
        return hidden.ToItems();
    }

    /// <summary>When GitHub can't be asked, the answer is no, to be safe.</summary>
    private async Task<bool> IsPublic(string name)
    {
        if (seen.TryGetValue(name, out var known) && TimeSpan.FromMilliseconds(Environment.TickCount64 - known.At) < remembered) return known.IsPublic;
        int answer;
        try
        {
            answer = await status(new Uri($"https://github.com/{name}")).ConfigureAwait(false);
        }
        catch (Exception error) when (error is HttpRequestException or OperationCanceledException or UriFormatException)
        {
            return false;
        }
        // Only these say something about the repository. Anything else is GitHub being busy or down.
        if (answer is not (200 or 404 or 451)) return false;
        seen[name] = (Environment.TickCount64, answer == 200);
        return answer == 200;
    }

    private static async Task<int> Ask(Uri address)
    {
        using var request = new HttpRequestMessage(HttpMethod.Head, address);
        request.Headers.UserAgent.ParseAdd("cv-scout");
        using var response = await web.SendAsync(request).ConfigureAwait(false);
        return (int)response.StatusCode;
    }
}

public sealed partial class Store
{
    /// <summary>Whether an employer can open a link. Only GitHub repositories are checked, because those can be private.</summary>
    public async Task<bool> IsPublic(string link) => (await links.HiddenRepositories(link).ConfigureAwait(false)).Count == 0;
}
