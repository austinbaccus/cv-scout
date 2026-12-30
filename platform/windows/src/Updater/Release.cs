using System.Text.Json;

namespace CVScout.Updater;

/// <summary>A version of the app that is on GitHub.</summary>
/// <param name="Page">What a person can open to download it themselves.</param>
/// <param name="Installer">Where the installer is.</param>
/// <param name="Sha256">The installer's checksum, as GitHub worked it out.</param>
public sealed record Release(string Version, Uri Page, Uri Installer, string Sha256)
{
    /// <summary>Each release has the apps for all platforms. Up to 0.3.53 this app had its own, with tags that start with "windows-v".</summary>
    private const string Tag = "v";
    private const string Checksum = "sha256:";
    private static readonly JsonSerializerOptions options = new() { PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower };

    private sealed record Asset(string Name, Uri BrowserDownloadUrl, string? Digest);
    private sealed record Listed(string TagName, Uri HtmlUrl, bool Draft, Asset[] Assets);

    /// <summary>The newest release in GitHub's list, if it's newer than <paramref name="version"/>.</summary>
    internal static Release? Newest(byte[] list, string version)
    {
        var releases = from release in JsonSerializer.Deserialize<Listed[]>(list, options)
            where !release.Draft && release.TagName.StartsWith(Tag, StringComparison.Ordinal)
            from file in release.Assets
            where file.Name.EndsWith(".exe", StringComparison.Ordinal) && file.Digest?.StartsWith(Checksum, StringComparison.Ordinal) == true
            select new Release(release.TagName[Tag.Length..], release.HtmlUrl, file.BrowserDownloadUrl, file.Digest![Checksum.Length..]);
        var newest = releases.MaxBy(release => Order(release.Version));
        return newest is not null && Order(newest.Version) > Order(version) ? newest : null;
    }

    /// <summary>"0.3.10" is newer than "0.3.9". What isn't a version is older than any.</summary>
    private static Version Order(string version) => System.Version.TryParse(version, out var order) ? order : new();
}
