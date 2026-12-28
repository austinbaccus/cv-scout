namespace CVScout.Core;

/// <summary>Where the app keeps its files. <paramref name="Shared"/> is what it ships with: the folders docs and instructions.</summary>
public sealed record Folders(string Database, string Resumes, string Shared)
{
    /// <summary>The passwords of accounts on job sites, for the browser that agents use.</summary>
    public string Passwords => Path.Combine(Path.GetDirectoryName(Database)!, "site-passwords.env");
}

/// <summary>
/// Changes with every import. A step gets it with its work and gives it back with the result, so that a site or resume it started on
/// before the import isn't mistaken for the one that has the same number now.
/// </summary>
public sealed record DataId
{
    internal Guid Value { get; } = Guid.NewGuid();
}

/// <summary>Work for a step.</summary>
public sealed record Handout<T>(DataId DataId, Items<T> Items);

/// <summary>
/// The records and the rules about them. Pages, the finder, the resume maker and the MCP server all use this, and nothing else opens
/// the database.
/// </summary>
public sealed partial class Store : IDisposable
{
    internal static readonly TimeSpan Day = TimeSpan.FromDays(1);

    private readonly LinkChecker links;
    private readonly TimeProvider clock;
    private volatile DataId dataId = new();

    public Database Database { get; }
    public Folders Folders { get; }

    public Store(Folders folders, LinkChecker? links = null, TimeProvider? clock = null)
    {
        (Folders, this.links, this.clock) = (folders, links ?? new LinkChecker(), clock ?? TimeProvider.System);
        Directory.CreateDirectory(Path.GetDirectoryName(folders.Database)!);
        Database = new Database(folders.Database);
        try
        {
            Schema.Migrate(Database);
        }
        catch
        {
            Database.Dispose();
            throw;
        }
        // The browser that agents use doesn't start without this file. If it can't be written, only accounts don't work.
        try
        {
            Database.Read(db => { FillPasswords(db); return true; });
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public DateTimeOffset Now => DateTimeOffset.FromMicros(clock.GetUtcNow().Micros);

    public DataId DataId => dataId;

    /// <summary>Call this inside a write, so that no import can come in between.</summary>
    private void Check(DataId? handedOut)
    {
        if (handedOut is not null && handedOut != dataId) throw new Problem("Other data was imported since this was handed out");
    }

    public void Dispose() => Database.Dispose();
}
