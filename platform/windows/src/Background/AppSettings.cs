using System.Net;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CVScout.Background;

/// <summary>What the user chose about the app itself. What they want from jobs is in the database.</summary>
public sealed record AppSettings
{
    /// <summary>How many hours after a site was read it can be read again.</summary>
    public static readonly Items<int> Intervals = [1, 3, 6, 12, 24];

    public int Port { get; init; } = 8080;

    /// <summary>Whether other computers on the network can connect. There is no password.</summary>
    public bool IsOpenToNetwork { get; init; }

    /// <summary>Extra names that this computer is reached under.</summary>
    public Items<string> AllowedHosts { get; init; } = [];
    public int FinderHours { get; init; } = 6;
    public bool IsSidebarShown { get; init; } = true;

    /// <summary>Whether the user knows that closing the window doesn't quit the app.</summary>
    public bool KnowsItStaysOpen { get; init; }

    /// <summary>The settings in a file. What it doesn't have, or what can't be used, is as in a new installation.</summary>
    public static AppSettings Read(string file)
    {
        try
        {
            var saved = Json.Read<AppSettings>(File.ReadAllText(file));
            return saved with
            {
                Port = saved.Port is > 0 and <= 65535 ? saved.Port : 8080, FinderHours = Intervals.Contains(saved.FinderHours) ? saved.FinderHours : 6,
            };
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            return new();
        }
    }

    public void Save(string file) => Store.WriteWhole(file, stream => JsonSerializer.Serialize(stream, this, Json.Readable));

    /// <summary>What the user typed on the settings page.</summary>
    public AppSettings With(string port, bool isOpenToNetwork, string names, int finderHours) => this with
    {
        Port = int.TryParse(port, out var number) && number is >= 1024 and <= 65535 ? number : throw new Problem("The port has to be from 1024 to 65535"),
        IsOpenToNetwork = isOpenToNetwork,
        AllowedHosts = names.ToLowerInvariant().Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries).ToItems(),
        FinderHours = finderHours,
    };

    [JsonIgnore]
    public ServerSettings Server => new(Port, IsOpenToNetwork) { AllowedHosts = AllowedHosts };

    /// <summary>Where the server is. From other computers, this one is reached under its name on the network.</summary>
    [JsonIgnore]
    public string Site => $"http://{(IsOpenToNetwork ? $"{Dns.GetHostName().ToLowerInvariant()}.local" : "127.0.0.1")}:{Port}";

    /// <summary>Where agents connect.</summary>
    [JsonIgnore]
    public string Address => $"{Site}/mcp";
}
