namespace CVScout.Background;

/// <summary>Where the app keeps its files, and what it ships with.</summary>
/// <param name="Data">The user's: the database, resumes, settings and log.</param>
/// <param name="Shipped">The folder of the program. It has the folders docs, instructions and shared, as the repository does.</param>
public sealed record AppFolders(string Data, string Shipped)
{
    /// <summary>CV_SCOUT_DATA puts the data somewhere else, such as for a test.</summary>
    public static AppFolders Current { get; } = new(
        Environment.GetEnvironmentVariable("CV_SCOUT_DATA")?.OrNull()
            ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CV Scout"),
        AppContext.BaseDirectory);

    /// <summary>Claude Code's own folder, for its slash commands and settings.</summary>
    public static string Claude { get; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude");

    public string Settings => Path.Combine(Data, "settings.json");
    public string Log => Path.Combine(Data, "logs", "app.log");
    public string Update => Path.Combine(Data, "update");
    public string Fonts => Path.Combine(Shipped, "shared", "fonts");

    /// <summary>What agents are told about each tool.</summary>
    public string Catalog => Path.Combine(Shipped, "shared", "mcp.json");

    /// <summary>The company boards that the finder starts with.</summary>
    public string Companies => Path.Combine(Shipped, "shared", "companies.csv");

    public Folders Store => new(Path.Combine(Data, "cv-scout.sqlite"), Path.Combine(Data, "resumes"), Shipped);
}
