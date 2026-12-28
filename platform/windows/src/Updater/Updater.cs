using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;

namespace CVScout.Updater;

/// <summary>Why there's no update. The message is shown to the user.</summary>
public sealed class UpdateProblem(string message) : Exception(message);

/// <summary>Finds a newer release of the app on GitHub, and runs its installer.</summary>
/// <param name="version">The version of this app.</param>
/// <param name="folder">For the download. It's emptied each time.</param>
public sealed class Updater(string version, string folder, Uri? list = null)
{
    private static readonly Uri releases = new("https://api.github.com/repos/austinbaccus/cv-scout/releases?per_page=100");

    // GitHub refuses programs that don't say what they are.
    private static readonly HttpClient web = new() { DefaultRequestHeaders = { { "User-Agent", "cv-scout" } } };

    /// <summary>
    /// The installer shows its progress and asks nothing. It waits until this app has quit, and opens the new one.
    /// </summary>
    private static readonly string[] arguments = ["/SILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/UPDATE"];

    /// <summary>The newest release, if it's newer than this app.</summary>
    public async Task<Release?> Find(CancellationToken stop = default)
    {
        using var time = CancellationTokenSource.CreateLinkedTokenSource(stop);
        time.CancelAfter(TimeSpan.FromSeconds(30));
        try
        {
            return Release.Newest(await web.GetByteArrayAsync(list ?? releases, time.Token).ConfigureAwait(false), version);
        }
        catch (Exception error) when (!stop.IsCancellationRequested && error is HttpRequestException or OperationCanceledException or JsonException)
        {
            throw new UpdateProblem("GitHub didn’t answer. Try again later.");
        }
    }

    private string Tried => Path.Combine(folder, "tried");

    /// <summary>Whether this release was installed before, and this is still the old app.</summary>
    public bool HasFailed(Release release) => File.Exists(Tried) && File.ReadAllText(Tried) == release.Version;

    /// <summary>Downloads the release and starts its installer. The caller has to quit the app then.</summary>
    public async Task Install(Release release, CancellationToken stop = default)
    {
        var installer = await Download(release, stop).ConfigureAwait(false);
        try
        {
            await File.WriteAllTextAsync(Tried, release.Version, stop).ConfigureAwait(false);
            using var _ = Process.Start(installer, arguments);
        }
        catch (System.ComponentModel.Win32Exception)
        {
            throw new UpdateProblem("Windows didn’t let the installer run. Download the new version from its page instead.");
        }
    }

    /// <summary>The installer, once it's sure to be the one that GitHub lists for the release.</summary>
    internal async Task<string> Download(Release release, CancellationToken stop = default)
    {
        if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
        Directory.CreateDirectory(folder);
        var place = Path.Combine(folder, "CV-Scout-Setup.exe");
        try
        {
            using var response = await web.GetAsync(release.Installer, HttpCompletionOption.ResponseHeadersRead, stop).ConfigureAwait(false);
            response.EnsureSuccessStatusCode();
            await using var file = File.Create(place);
            await response.Content.CopyToAsync(file, stop).ConfigureAwait(false);
        }
        catch (Exception error) when (error is HttpRequestException or IOException)
        {
            throw new UpdateProblem("The download failed. Try again later.");
        }
        await using (var file = File.OpenRead(place))
        {
            var checksum = Convert.ToHexString(await SHA256.HashDataAsync(file, stop).ConfigureAwait(false));
            if (checksum.Equals(release.Sha256, StringComparison.OrdinalIgnoreCase)) return place;
        }
        File.Delete(place);
        throw new UpdateProblem("The download was damaged on the way. Try again.");
    }
}
