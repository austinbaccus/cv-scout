using System.Net;
using System.Net.Sockets;
using CVScout.Background;

namespace CVScout.Tests.Background;

public sealed class BackgroundTests : IDisposable
{
    private readonly Installation installation = new();
    private readonly AppFolders folders;
    private readonly Log log;

    public BackgroundTests()
    {
        folders = new(installation.Folder, Installation.Repository);
        log = new(folders.Log);
    }

    public void Dispose() => installation.Dispose();

    private static int FreePort()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        return ((IPEndPoint)listener.LocalEndpoint).Port;
    }

    private static async Task Until(Func<bool> isTrue)
    {
        for (var tries = 0; !isTrue(); tries++)
        {
            Assert.True(tries < 400, "It took too long");
            await Task.Delay(25);
        }
    }

    [Fact]
    public async Task TheServerMovesToAnotherPort()
    {
        var (first, second) = (FreePort(), FreePort());
        await using var steps = new Steps(installation.Store, folders, "0.3.1", log);
        steps.Start(new() { Port = first }, finds: false);
        await Until(() => steps.Server.Port == first);
        steps.Use(new() { Port = second }, finds: false);
        await Until(() => steps.Server.Port == second);
        using var freed = new TcpListener(IPAddress.Loopback, first);
        freed.Start();
    }

    [Fact]
    public async Task ATakenPortIsSaid()
    {
        using var other = new TcpListener(IPAddress.Loopback, 0);
        other.Start();
        var port = ((IPEndPoint)other.LocalEndpoint).Port;
        await using var steps = new Steps(installation.Store, folders, "0.3.1", log);
        steps.Start(new() { Port = port }, finds: false);
        await Until(() => steps.Server.Problem is not null);
        Assert.Contains($"another program uses port {port}", steps.Server.Text, StringComparison.Ordinal);
    }

    [Fact]
    public void SettingsAreKept()
    {
        Assert.Equal(new(), AppSettings.Read(folders.Settings));
        var settings = new AppSettings().With("9000", true, "Desk, , my-pc.lan", 12) with { IsSidebarShown = false };
        settings.Save(folders.Settings);
        Assert.Equal(settings, AppSettings.Read(folders.Settings));
        Assert.DoesNotContain("http", File.ReadAllText(folders.Settings), StringComparison.Ordinal);
        Assert.Equal(["desk", "my-pc.lan"], settings.AllowedHosts);
        Assert.Throws<Problem>(() => settings.With("80", false, "", 6));
        File.WriteAllText(folders.Settings, """{"port": 0, "finder_hours": 5, "is_open_to_network": true}""");
        Assert.Equal(new() { IsOpenToNetwork = true }, AppSettings.Read(folders.Settings));
        File.WriteAllText(folders.Settings, "{");
        Assert.Equal(new(), AppSettings.Read(folders.Settings));
    }

    [Fact]
    public void EveryHarnessGetsTheAddress()
    {
        const string Passwords = @"C:\Users\Sam Doe\AppData\Local\CV Scout\site-passwords.env";
        var local = Harness.All(new() { Port = 9000 }, ["find-jobs"], Passwords);
        Assert.Equal(["Claude Code", "Codex", "Claude Desktop", "Antigravity", "Local harness"], local.Select(harness => harness.Name));
        // The browser gets the passwords, also from a folder with a space.
        Assert.All(local, harness => Assert.Contains(harness.Steps, step => step.Code is { } code && code.Contains("--secrets", StringComparison.Ordinal)
            && (code.Contains(Passwords, StringComparison.Ordinal) || code.Contains(Passwords.Replace(@"\", @"\\", StringComparison.Ordinal), StringComparison.Ordinal))));
        Assert.All(local, harness => Assert.Contains(harness.Steps, step => step.Code?.Contains("http://127.0.0.1:9000/mcp", StringComparison.Ordinal) == true));
        foreach (var code in local.SelectMany(harness => harness.Steps).Select(step => step.Code).OfType<string>().Where(code => code.StartsWith('{')))
            Assert.Equal(2, System.Text.Json.Nodes.JsonNode.Parse(code)!["mcpServers"]!.AsObject().Count);
        // From another computer, the commands have to be fetched.
        var open = Harness.All(new() { IsOpenToNetwork = true }, ["find-jobs"], Passwords);
        Assert.Equal(local[0].Steps.Count + 2, open[0].Steps.Count);
    }

    [Fact]
    public void TheLogOnlyHasTheKindOfAnError()
    {
        log.Write("It failed", new InvalidOperationException("Sam Doe"));
        var text = File.ReadAllText(folders.Log);
        Assert.Contains("It failed (InvalidOperationException, ", text, StringComparison.Ordinal);
        Assert.DoesNotContain("Sam", text, StringComparison.Ordinal);
        File.WriteAllText(folders.Log, new string('x', 1_000_001));
        log.Write("It goes on");
        Assert.True(new FileInfo(folders.Log).Length < 100);
        Assert.True(File.Exists(Path.ChangeExtension(folders.Log, ".old.log")));
    }

    [Theory]
    [InlineData(0, "just now")]
    [InlineData(59, "59 min ago")]
    [InlineData(60 * 23, "23 h ago")]
    [InlineData(60 * 24 * 30, "30 d ago")]
    public void TimesAreShort(int minutes, string text)
    {
        var now = DateTimeOffset.UtcNow;
        Assert.Equal(text, now.AddMinutes(-minutes).Ago(now));
    }

    [Fact]
    public void NamesOfStagesAndNumbers()
    {
        Assert.Equal(["Applied", "Phone screen", "Round 1", "Round 2", "Round 3", "Round 4", "Round 5", "Final round"], Enum.GetValues<Stage>().Select(stage => stage.Label));
        Assert.Equal(("1 job", "2,000 jobs"), (1.Of("job"), 2000.Of("job")));
        Assert.Equal(("512 bytes", "134 KB", "24.1 MB"), (512L.FileSize(), 134_100L.FileSize(), 24_100_000L.FileSize()));
    }
}
