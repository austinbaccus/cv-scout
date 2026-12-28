using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace CVScout.JobFinder;

/// <summary>Why a site couldn't be read. The messages are shown on the Sources page.</summary>
internal class SiteProblem(string message) : Exception(message);

/// <summary>The site refuses requests for now, because it got too many.</summary>
internal sealed class SiteBusy() : SiteProblem("The site is refusing requests because there were too many");

/// <summary>The company has no board there, or not any more.</summary>
internal sealed class NoSuchBoard(string message) : SiteProblem(message);

/// <summary>This computer isn't connected, which says nothing about the site. So it isn't a <see cref="SiteProblem"/>.</summary>
internal sealed class Offline() : Exception("This computer isn't connected to the internet");

/// <param name="Url">Where the answer came from in the end, after being sent on.</param>
public sealed record WebAnswer(int Status, byte[]? Body = null, Uri? Url = null, long? Length = null)
{
    public byte[] Body { get; init; } = Body ?? [];
    internal bool IsError => Status >= 400;
}

/// <summary>The finder's way to the web. Tests put a pretend one in its place.</summary>
public sealed class Web(Func<HttpRequestMessage, CancellationToken, Task<WebAnswer>> send)
{
    /// <summary>The real one. It keeps no cookies and says nothing about the user.</summary>
    public static Web Live()
    {
        var client = new HttpClient(new SocketsHttpHandler
        {
            UseCookies = false, AutomaticDecompression = DecompressionMethods.All, PooledConnectionLifetime = TimeSpan.FromMinutes(10),
        }) { Timeout = Timeout.InfiniteTimeSpan };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (compatible; job-feed-reader/1.0)");
        return new(async (request, stop) =>
        {
            using var response = await client.SendAsync(request, stop).ConfigureAwait(false);
            var body = await response.Content.ReadAsByteArrayAsync(stop).ConfigureAwait(false);
            return new((int)response.StatusCode, body, response.RequestMessage?.RequestUri, response.Content.Headers.ContentLength);
        });
    }

    /// <summary>
    /// Asks for an address. Only throws <see cref="SiteProblem"/>, <see cref="Offline"/>, or OperationCanceledException when the finder has
    /// to stop.
    /// </summary>
    internal async Task<WebAnswer> Ask(
        string url, int seconds, CancellationToken stop, HttpMethod? method = null, HttpContent? body = null, params (string Name, string Value)[] headers)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var address)) throw new SiteProblem("The site's address can't be opened");
        using var request = new HttpRequestMessage(method ?? HttpMethod.Get, address) { Content = body };
        foreach (var (name, value) in headers) request.Headers.TryAddWithoutValidation(name, value);
        using var time = CancellationTokenSource.CreateLinkedTokenSource(stop);
        time.CancelAfter(TimeSpan.FromSeconds(seconds));
        try
        {
            return await send(request, time.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested)
        {
            throw new SiteProblem("The site took too long to answer");
        }
        catch (Exception error) when (error is HttpRequestException or IOException)
        {
            stop.ThrowIfCancellationRequested();
            if (IsOffline(error)) throw new Offline();
            throw new SiteProblem((error as HttpRequestException)?.HttpRequestError switch
            {
                HttpRequestError.NameResolutionError => "There's no site at this address",
                HttpRequestError.SecureConnectionError => "The site has no safe connection",
                _ => "Couldn't reach the site",
            });
        }
    }

    /// <summary>"Try again" is what looking up a name gives when nobody answers, and "host not found" when it doesn't exist.</summary>
    private static bool IsOffline(Exception error) =>
        error.InnerException is SocketException { SocketErrorCode: SocketError.TryAgain or SocketError.NetworkDown or SocketError.NetworkUnreachable }
        || (error.InnerException is SocketException && !NetworkInterface.GetIsNetworkAvailable());
}

internal static class Addresses
{
    /// <summary>Written so that it can be part of an address.</summary>
    public static string InAddress(this string text, char? keeping = null) =>
        keeping is { } mark ? string.Join(mark, text.Split(mark).Select(Uri.EscapeDataString)) : Uri.EscapeDataString(text);
}
