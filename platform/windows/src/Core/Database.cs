using System.Collections.Concurrent;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;

namespace CVScout.Core;

/// <summary>The database file. Many threads can read it at the same time, while one of them writes.</summary>
public sealed class Database : IDisposable
{
    private readonly string address;
    private readonly ConcurrentBag<SqliteConnection> readers = [];
    private readonly Lock writing = new();
    private readonly SqliteConnection writer;
    private bool isClosed;

    /// <summary>After every change, on the thread that made it.</summary>
    public event Action? Changed;

    internal Database(string path)
    {
        address = new SqliteConnectionStringBuilder { DataSource = path, Pooling = false, DefaultTimeout = 30 }.ToString();
        writer = Open();
        // Reading goes on while something is written.
        Run(writer, "PRAGMA journal_mode = WAL");
        Run(writer, "PRAGMA synchronous = NORMAL");
    }

    private SqliteConnection Open()
    {
        var connection = new SqliteConnection(address);
        connection.Open();
        Run(connection, "PRAGMA foreign_keys = ON");
        // Lower case in every language. SQLite's own only knows English.
        connection.CreateFunction("fold", (string? text) => text?.ToLowerInvariant(), isDeterministic: true);
        connection.CreateFunction("is_remote", (string? workplace, string? location) => IsRemote(workplace, location), isDeterministic: true);
        return connection;
    }

    private static readonly Regex remote = Pattern.Loose(@"(?<![\w])remote(?![\w])");

    /// <summary>Some postings only say in the location that a job is remote.</summary>
    internal static bool IsRemote(string? workplace, string? location) => workplace is null ? remote.IsMatch(location ?? "") : workplace == "remote";

    private static void Run(SqliteConnection connection, string sql)
    {
        using var command = connection.CreateCommand();
        command.CommandText = sql;
        command.ExecuteNonQuery();
    }

    /// <summary>Everything that <paramref name="work"/> reads is from one moment.</summary>
    public T Read<T>(Func<Db, T> work)
    {
        ObjectDisposedException.ThrowIf(isClosed, this);
        if (!readers.TryTake(out var connection)) connection = Open();
        try
        {
            using var transaction = connection.BeginTransaction(deferred: true);
            return work(new Db(connection, transaction));
        }
        finally
        {
            if (isClosed) connection.Dispose(); else readers.Add(connection);
        }
    }

    /// <summary>All of the changes are kept, or none if it throws.</summary>
    public T Write<T>(Func<Db, T> work)
    {
        T result;
        lock (writing)
        {
            ObjectDisposedException.ThrowIf(isClosed, this);
            using var transaction = writer.BeginTransaction();
            result = work(new Db(writer, transaction));
            transaction.Commit();
        }
        Changed?.Invoke();
        return result;
    }

    public void Write(Action<Db> work) => Write(db => { work(db); return true; });

    /// <summary>Gives the space of deleted records back to the disk. It can wait for the next time if something else is reading.</summary>
    internal void Vacuum()
    {
        lock (writing)
        {
            try { Run(writer, "VACUUM"); } catch (SqliteException) { }
        }
    }

    public void Dispose()
    {
        lock (writing)
        {
            if (isClosed) return;
            isClosed = true;
            while (readers.TryTake(out var reader)) reader.Dispose();
            writer.Dispose();
        }
    }
}

/// <summary>The database during one read or write.</summary>
public sealed class Db(SqliteConnection connection, SqliteTransaction transaction)
{
    /// <summary>Returns how many rows changed.</summary>
    internal int Run(string sql, params ReadOnlySpan<(string Name, object? Value)> values)
    {
        using var command = Command(sql, values);
        return command.ExecuteNonQuery();
    }

    internal Items<T> All<T>(string sql, Func<Row, T> read, params ReadOnlySpan<(string Name, object? Value)> values) => Each(sql, values, read).ToItems();

    internal T? First<T>(string sql, Func<Row, T> read, params ReadOnlySpan<(string Name, object? Value)> values) => Each(sql, values, read).FirstOrDefault();

    /// <summary>The first value of the first row, or 0.</summary>
    internal long Number(string sql, params ReadOnlySpan<(string Name, object? Value)> values)
    {
        using var command = Command(sql, values);
        return command.ExecuteScalar() is long number ? number : 0;
    }

    internal bool IsTrue(string sql, params ReadOnlySpan<(string Name, object? Value)> values) => Number(sql, values) != 0;

    /// <summary>The first value of the first row, if there is one.</summary>
    internal string? Text(string sql, params ReadOnlySpan<(string Name, object? Value)> values)
    {
        using var command = Command(sql, values);
        return command.ExecuteScalar() as string;
    }

    internal long LastId => Number("SELECT last_insert_rowid()");

    /// <summary>To run the same statement many times.</summary>
    internal SqliteCommand Command(string sql, params ReadOnlySpan<(string Name, object? Value)> values)
    {
        var command = connection.CreateCommand();
        (command.CommandText, command.Transaction) = (sql, transaction);
        foreach (var (name, value) in values) command.Parameters.AddWithValue("$" + name, Stored(value));
        return command;
    }

    private IEnumerable<T> Each<T>(string sql, ReadOnlySpan<(string, object?)> values, Func<Row, T> read) => Each(Command(sql, values), read);

    private static IEnumerable<T> Each<T>(SqliteCommand command, Func<Row, T> read)
    {
        using (command)
        {
            using var rows = command.ExecuteReader();
            while (rows.Read()) yield return read(new Row(rows));
        }
    }

    internal static object Stored(object? value) => value switch
    {
        null => DBNull.Value,
        DateTimeOffset time => time.Micros,
        bool flag => flag ? 1L : 0L,
        _ => value,
    };
}

/// <summary>One row, by the names of its columns.</summary>
internal readonly struct Row(SqliteDataReader values)
{
    private int? Place(string name) => values.GetOrdinal(name) is var place && values.IsDBNull(place) ? null : place;

    public string Text(string name) => values.GetString(values.GetOrdinal(name));
    public string? TextOrNull(string name) => Place(name) is { } place ? values.GetString(place) : null;
    public long Id(string name) => values.GetInt64(values.GetOrdinal(name));
    public long? IdOrNull(string name) => Place(name) is { } place ? values.GetInt64(place) : null;
    public int Number(string name) => values.GetInt32(values.GetOrdinal(name));
    public int? NumberOrNull(string name) => Place(name) is { } place ? values.GetInt32(place) : null;
    public bool Flag(string name) => values.GetInt64(values.GetOrdinal(name)) != 0;
    public DateTimeOffset Time(string name) => DateTimeOffset.FromMicros(values.GetInt64(values.GetOrdinal(name)));
    public DateTimeOffset? TimeOrNull(string name) => Place(name) is { } place ? DateTimeOffset.FromMicros(values.GetInt64(place)) : null;
    public T Choice<T>(string name) where T : struct, Enum => Wire.Find<T>(Text(name)) ?? throw new InvalidDataException($"The database has an unknown {name}");
    public T? ChoiceOrNull<T>(string name) where T : struct, Enum => Wire.Find<T>(TextOrNull(name));
    public Items<T> List<T>(string name) => TextOrNull(name) is { } text ? Json.Read<Items<T>>(text) : [];
    public object? Value(int place) => values.IsDBNull(place) ? null : values.GetValue(place);
}

internal static class Times
{
    extension(DateTimeOffset time)
    {
        /// <summary>How the database keeps a time.</summary>
        public long Micros => (time.UtcTicks - DateTimeOffset.UnixEpoch.Ticks) / TimeSpan.TicksPerMicrosecond;

        public static DateTimeOffset FromMicros(long micros) => DateTimeOffset.UnixEpoch.AddTicks(micros * TimeSpan.TicksPerMicrosecond);
    }
}
