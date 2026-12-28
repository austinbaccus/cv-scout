using System.Net;
using System.Text.Json;
using CVScout.Updater;
using Finder = CVScout.Updater.Updater;

namespace CVScout.Tests.Updater;

public sealed class UpdaterTests
{
    private static object Listed(string tag, string file = "CV-Scout-Setup.exe", string? digest = "sha256:ab", bool draft = false) => new
    {
        tag_name = tag, html_url = $"https://example.com/{tag}", draft,
        assets = new[] { new { name = "notes.txt", browser_download_url = "https://example.com/a", digest }, new { name = file, browser_download_url = $"https://example.com/{tag}.exe", digest } },
    };

    private static Release? Newest(params object[] releases) => Release.Newest(JsonSerializer.SerializeToUtf8Bytes(releases), "0.3.9");

    [Fact]
    public void OnlyNewerReleasesOfThisAppCount()
    {
        Assert.Equal(
            new("0.3.11", new("https://example.com/windows-v0.3.11"), new("https://example.com/windows-v0.3.11.exe"), "ab"),
            Newest(Listed("v0.4.1"), Listed("mac-v0.5.0"), Listed("windows-v0.3.10"), Listed("windows-v0.3.11"), Listed("windows-v0.3.2")));
        Assert.Null(Newest(Listed("windows-v0.3.9"), Listed("mac-v9.0.0")));
        Assert.Null(Newest(Listed("windows-v1.0.0", draft: true), Listed("windows-v1.0.1", digest: null), Listed("windows-v1.0.2", file: "a.zip"), Listed("windows-vNext")));
        Assert.Null(Newest());
        Assert.Throws<JsonException>(() => Release.Newest("{}"u8.ToArray(), "0.3.9"));
    }

    [Theory]
    [InlineData("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", HttpStatusCode.OK, null)]
    [InlineData("00", HttpStatusCode.OK, "damaged")]
    [InlineData("00", HttpStatusCode.NotFound, "failed")]
    public async Task OnlyAWholeDownloadIsUsed(string sha256, HttpStatusCode status, string? problem)
    {
        using var server = new HttpListener { Prefixes = { "http://127.0.0.1:58231/" } };
        server.Start();
        var answering = server.GetContextAsync().ContinueWith(request =>
        {
            using var response = request.Result.Response;
            response.StatusCode = (int)status;
            response.OutputStream.Write("abc"u8);
        });
        var folder = Path.Combine(Path.GetTempPath(), $"cv-scout-update-{Guid.NewGuid():N}");
        var page = new Uri("http://127.0.0.1:58231/");
        var work = new Finder("0.3.9", folder).Download(new("1", page, page, sha256));
        if (problem is null) Assert.Equal("abc", File.ReadAllText(await work));
        else Assert.Contains(problem, (await Assert.ThrowsAsync<UpdateProblem>(() => work)).Message);
        await answering;
        Assert.Equal(problem is null, File.Exists(Path.Combine(folder, "CV-Scout-Setup.exe")));
        Directory.Delete(folder, recursive: true);
    }
}
