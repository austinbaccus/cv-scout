using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Data.Sqlite;
using Column = (string Name, CVScout.Core.ColumnKind Kind);

namespace CVScout.Core;

public sealed record DataFileContents(DateTimeOffset ExportedAt, int Applications, int Jobs, int Sources, int Resumes);

internal enum ColumnKind { Number, Flag, Text, Time, List, Json }

/// <summary>What's in the file. Migrations are the portable version's that the tables had, and Tables has the columns in the order they're written.</summary>
internal sealed record AboutFile(
    string Format, int Version, DateTimeOffset ExportedAt, Items<string> Migrations, Dictionary<string, Items<string>> Tables,
    int Applications, int Jobs, int Sources, int Resumes)
{
    public const string CurrentFormat = "cv-scout-data";

    /// <summary>What it was before the app got its new name. Files from then still work.</summary>
    public const string OldFormat = "career-blops-data";
    public const int CurrentVersion = 1;
}

/// <summary>The tables of the file. They're the portable version's, and each comes after those it refers to.</summary>
/// <param name="Since">How many migrations a file has when it has this table.</param>
/// <param name="Later">Columns that came later, and how many migrations a file has when it has them.</param>
internal sealed record FileTable(string Name, Column[] Columns, int Since = 0, params (string Column, int Since)[] Later)
{
    /// <summary>The migrations of the portable version's database. Export everything came with the 12th.</summary>
    public static readonly string[] Migrations =
    [
        "0001_init.sql", "0002_separate_finder.sql", "0003_profile.sql", "0004_agent_steps.sql", "0005_fit.sql", "0006_unrated.sql",
        "0007_source_kind.sql", "0008_many_companies.sql", "0009_saronic_site.sql", "0010_documents.sql", "0011_own_sources.sql",
        "0012_answer_company.sql", "0013_decided_by_user.sql", "0014_resume_screenings.sql", "0015_blocker_kind.sql",
    ];
    public const int OldestMigrations = 12;

    public string ColumnNames => string.Join(", ", Columns.Select(column => column.Name));

    private const ColumnKind Number = ColumnKind.Number, Flag = ColumnKind.Flag, Text = ColumnKind.Text, Time = ColumnKind.Time, List = ColumnKind.List,
        Json = ColumnKind.Json;

    public static readonly FileTable[] All =
    [
        new("sources",
        [
            ("id", Number), ("name", Text), ("url", Text), ("enabled", Flag), ("feed", Text), ("board", Text), ("check_requested", Flag),
            ("last_checked_at", Time), ("last_error", Text), ("created_at", Time), ("reader", Text), ("kind", Text), ("imported", Flag),
            ("industry", Text), ("listed", Number),
        ]),
        new("jobs",
        [
            ("id", Number), ("source_id", Number), ("url", Text), ("apply_url", Text), ("company", Text), ("title", Text), ("location", Text),
            ("workplace", Text), ("pay_min", Number), ("pay_max", Number), ("description", Text), ("fingerprint", Text), ("preferred", Flag),
            ("status", Text), ("decided_by", Text), ("rank", Number), ("reason", Text), ("posted_at", Time), ("found_at", Time),
            ("last_seen_at", Time), ("closed_at", Time), ("fit", Number), ("fit_reason", Text), ("fit_by", Text), ("score", Number),
        ]),
        new("applications",
        [
            ("id", Number), ("job_id", Number), ("stage", Text), ("outcome", Text), ("resume", Text), ("notes", Text), ("applied_at", Time),
            ("updated_at", Time),
        ]),
        new("application_events", [("id", Number), ("application_id", Number), ("stage", Text), ("outcome", Text), ("at", Time)]),
        new("profile",
        [
            ("only_row", Flag), ("pay_min", Number), ("pay_max", Number), ("desired_salary", Number), ("years_min", Number),
            ("years_max", Number), ("workplaces", List), ("prefer_remote", Flag), ("preferred_places", List), ("anywhere_in_us", Flag),
            ("notes", Text), ("updated_at", Time), ("job_titles", List), ("industries", List), ("find_companies", Flag),
        ]),
        new("resumes",
        [
            ("id", Number), ("job_id", Number), ("content", Json), ("state", Text), ("problems", List), ("file", Text), ("page_fill", Number),
            ("feedback", Text), ("created_at", Time),
        ]),
        new("resume_screenings",
        [
            ("id", Number), ("resume_id", Number), ("verdict", Text), ("reasons", List), ("changes", List), ("requirements", Json),
            ("overruled_at", Time), ("created_at", Time),
        ], Since: 14),
        new("drafts",
        [
            ("job_id", Number), ("form_url", Text), ("answers", Json), ("missing", Json), ("blocker", Text), ("state", Text), ("version", Number),
            ("note", Text), ("approved_at", Time), ("started_at", Time), ("updated_at", Time), ("blocker_kind", Text),
        ], Later: ("blocker_kind", 15)),
        new("saved_answers", [("id", Number), ("job_id", Number), ("question", Text), ("answer", Text), ("at", Time), ("company", Text)]),
        new("candidates",
        [
            ("id", Number), ("feed", Text), ("board", Text), ("name", Text), ("industry", Text), ("found_at", Time), ("checked_at", Time),
            ("state", Text),
        ]),
        new("candidate_searches", [("at", Time)]),
        new("document_versions", [("id", Number), ("name", Text), ("text", Text), ("note", Text), ("saved_at", Time)]),
    ];
}

/// <summary>
/// Everything in this installation as one file: the whole database and the finished resumes. It moves an installation to another computer,
/// or from another version of CV Scout to this one and back. The file is a zip with a list of what's in it (about.json), one file per table,
/// and the resumes. shared/data-file.md describes it.
/// </summary>
public sealed partial class Store
{
    // Export

    /// <summary>Write everything to a file, replacing one that's there.</summary>
    public void ExportEverything(string destination) => WriteWhole(destination, file =>
    {
        using var archive = new ZipArchive(file, ZipArchiveMode.Create);
        // One moment in time for all tables, although the finder goes on working.
        var (applications, jobs, sources) = Database.Read(db =>
        {
            var rows = FileTable.All.ToDictionary(table => table.Name, table => Export(db, table, archive));
            return (rows["applications"], rows["jobs"], rows["sources"]);
        });
        var resumes = 0;
        foreach (var resume in ResumeFiles())
        {
            // It may have been deleted just now.
            if (FindResumeFile(resume.Name) is not { } path) continue;
            archive.CreateEntryFromFile(path, $"resumes/{resume.Name}");
            resumes++;
        }
        using var about = archive.CreateEntry("about.json").Open();
        JsonSerializer.Serialize(about, new AboutFile(
            AboutFile.CurrentFormat, AboutFile.CurrentVersion, Now, FileTable.Migrations.ToItems(),
            FileTable.All.ToDictionary(table => table.Name, table => table.Columns.Select(column => column.Name).ToItems()),
            applications, jobs, sources, resumes), Json.Readable);
    });

    /// <summary>Returns how many rows there were.</summary>
    private static int Export(Db db, FileTable table, ZipArchive archive)
    {
        using var writer = new StreamWriter(archive.CreateEntry($"tables/{table.Name}").Open(), new UTF8Encoding(false));
        using var command = db.Command($"SELECT {table.ColumnNames} FROM {table.Name}");
        using var rows = command.ExecuteReader();
        var count = 0;
        for (; rows.Read(); count++)
            writer.Write(PostgresText.Line(table.Columns.Select((column, place) => rows.IsDBNull(place) ? null : Written(rows, place, column.Kind))));
        return count;
    }

    private static string Written(SqliteDataReader row, int place, ColumnKind kind) => kind switch
    {
        ColumnKind.Number => row.GetInt64(place).ToString(CultureInfo.InvariantCulture),
        ColumnKind.Flag => row.GetInt64(place) != 0 ? "t" : "f",
        ColumnKind.Time => PostgresText.Write(DateTimeOffset.FromMicros(row.GetInt64(place))),
        ColumnKind.List => PostgresText.Write(Json.Read<Items<string>>(row.GetString(place))),
        // PostgreSQL's text can't have this character. Nothing here should, but one bad posting mustn't spoil the file.
        _ => row.GetString(place).Replace("\0", ""),
    };

    // Import

    /// <summary>What's in a file, without importing it.</summary>
    public DataFileContents LookInside(string file)
    {
        using var archive = OpenDataFile(file);
        var about = About(archive);
        return new(about.ExportedAt, about.Applications, about.Jobs, about.Sources, about.Resumes);
    }

    /// <summary>Replace the whole database with what's in the file. If anything goes wrong, nothing changes.</summary>
    public void ImportEverything(string file)
    {
        using var archive = OpenDataFile(file);
        var about = About(archive);
        string? unpacked = null;
        try
        {
            unpacked = UnpackResumes(archive);
            Database.Write(db =>
            {
                // While nothing else can write, so whatever the steps hand in from now on is refused.
                dataId = new();
                foreach (var table in FileTable.All.Reverse()) db.Run($"DELETE FROM {table.Name}");
                foreach (var table in FileTable.All.Where(table => table.Since <= about.Migrations.Count))
                {
                    var rows = Fill(db, table, archive, about);
                    var expected = table.Name switch { "jobs" => about.Jobs, "applications" => about.Applications, "sources" => about.Sources, _ => rows };
                    if (expected != rows) throw new PostgresText.Damaged($"{table.Name} isn't complete");
                }
                if (db.Number("SELECT count(*) FROM profile") != 1) throw new PostgresText.Damaged("there is no profile");
                db.Run(Schema.SortBlockers);
                // An approval doesn't travel. In an old copy, the application may have been sent since, and the installation it came from
                // may still send it.
                db.Run("UPDATE drafts SET state = 'ready', approved_at = NULL, version = version + 1 WHERE state = 'approved'");
                // Last, when the database has taken everything.
                if (unpacked is not null) MoveResumes(unpacked);
            });
        }
        catch (PostgresText.Damaged error)
        {
            throw new Problem($"Nothing was imported. The file is damaged ({error.Message})");
        }
        catch (SqliteException error) when (error.SqliteErrorCode is SQLitePCL.raw.SQLITE_CONSTRAINT or SQLitePCL.raw.SQLITE_MISMATCH)
        {
            throw new Problem("Nothing was imported. The file is damaged (its records don't fit together)");
        }
        catch (SqliteException error)
        {
            throw new Problem($"Nothing was imported, because the database had a problem ({error.Message})");
        }
        catch (InvalidDataException)
        {
            throw new Problem("Nothing was imported. The file is damaged (it can't be unpacked)");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            throw new Problem($"Nothing was imported. CV Scout can't write the resumes ({error.Message})");
        }
        finally
        {
            if (unpacked is not null && Directory.Exists(unpacked)) Directory.Delete(unpacked, recursive: true);
        }
    }

    private static ZipArchive OpenDataFile(string file)
    {
        try
        {
            return ZipFile.OpenRead(file);
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException)
        {
            throw new Problem("This isn't a file with exported data");
        }
    }

    private static AboutFile About(ZipArchive archive)
    {
        AboutFile? about = null;
        try
        {
            using var entry = archive.GetEntry("about.json")?.Open();
            if (entry is not null) about = JsonSerializer.Deserialize<AboutFile>(entry, Json.Options);
        }
        catch (Exception error) when (error is JsonException or InvalidDataException) { }
        if (about?.Format is not (AboutFile.CurrentFormat or AboutFile.OldFormat)) throw new Problem("This isn't a file with exported data");
        if (about.Version > AboutFile.CurrentVersion || about.Migrations.Except(FileTable.Migrations).Any())
            throw new Problem("This file is from a newer version of CV Scout. Update this one first");
        if (about.Migrations.Count < FileTable.OldestMigrations || !about.Migrations.SequenceEqual(FileTable.Migrations.Take(about.Migrations.Count)))
            throw new Problem("The file's list of migrations is damaged");
        return about;
    }

    /// <summary>Returns how many rows there were.</summary>
    private static int Fill(Db db, FileTable table, ZipArchive archive, AboutFile about)
    {
        var given = about.Tables.GetValueOrDefault(table.Name) ?? [];
        var expected = table.Columns.Select(column => column.Name).Except(table.Later.Where(later => later.Since > about.Migrations.Count).Select(later => later.Column));
        if (!given.Order().SequenceEqual(expected.Order()) || archive.GetEntry($"tables/{table.Name}") is not { } entry)
            throw new PostgresText.Damaged($"the table {table.Name} is missing");
        var kinds = given.Select(name => table.Columns.First(column => column.Name == name).Kind).ToItems();
        var places = given.Index().ToDictionary(column => column.Item, column => column.Index);
        // A column that the file doesn't have, because it only exists here.
        Items<string> columns = table.Name == "jobs" ? [.. given, "company_key"] : given;
        using var insert = db.Command(
            $"INSERT INTO {table.Name} ({string.Join(", ", columns)}) VALUES ({string.Join(", ", columns.Select(name => $"${name}"))})",
            [.. columns.Select(name => (name, (object?)null))]);
        var isBeforeNewWords = about.Migrations.Count < 13;
        var count = 0;
        using var rows = entry.Open();
        foreach (var line in PostgresText.Lines(rows, table.Name))
        {
            var fields = PostgresText.Fields(line);
            if (fields.Length != given.Count) throw new PostgresText.Damaged($"a row of {table.Name} has too few or too many values");
            if (isBeforeNewWords) UseNewWords(table.Name, places, fields);
            for (var i = 0; i < fields.Length; i++) insert.Parameters[i].Value = Db.Stored(fields[i] is { } text ? Read(text, kinds[i]) : null);
            if (table.Name == "jobs") insert.Parameters[fields.Length].Value = (fields[places["company"]] ?? "").ToLowerInvariant();
            insert.ExecuteNonQuery();
            count++;
        }
        return count;
    }

    private static object Read(string text, ColumnKind kind) => kind switch
    {
        ColumnKind.Number => long.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var number)
            ? number : throw new PostgresText.Damaged("a number is written wrongly"),
        ColumnKind.Flag => text is "t" or "f" ? text == "t" : throw new PostgresText.Damaged("a yes or no is written wrongly"),
        ColumnKind.Time => PostgresText.Time(text) ?? throw new PostgresText.Damaged("a time is written wrongly"),
        ColumnKind.List => Json.Write(PostgresText.List(text)),
        _ => text,
    };

    /// <summary>
    /// What the portable version's 13th migration did. Before it, what the user decided was marked with another word, which is whatever isn't
    /// one of the known ones.
    /// </summary>
    private static void UseNewWords(string table, Dictionary<string, int> places, string?[] fields)
    {
        void Change<T>(string column, T word) where T : struct, Enum
        {
            if (fields[places[column]] is { } value && Wire.Find<T>(value) is null) fields[places[column]] = word.Name();
        }
        if (table == "jobs")
        {
            Change("decided_by", Decider.User);
            Change("fit_by", Decider.User);
        }
        else if (table == "drafts")
        {
            Change("state", Core.DraftState.NeedsUser);
            if (fields[places["answers"]] is not { } text || Parse(text) is not JsonArray answers) return;
            foreach (var answer in answers.OfType<JsonObject>())
                if (Wire.Find<AnswerSource>(answer["source"]?.ToString()) is null) answer["source"] = AnswerSource.User.Name();
            fields[places["answers"]] = answers.ToJsonString(Json.Options);
        }
    }

    /// <summary>null if it isn't JSON, which the database then refuses.</summary>
    private static JsonNode? Parse(string text)
    {
        try { return JsonNode.Parse(text); } catch (JsonException) { return null; }
    }

    private static Problem ForbiddenName => new("The file has a resume with a name that isn't allowed");

    private string? UnpackResumes(ZipArchive archive)
    {
        const string start = "resumes/";
        // A name that ends in "/" is a folder.
        var entries = archive.Entries.Where(entry => entry.FullName.StartsWith(start, StringComparison.Ordinal) && !entry.FullName.EndsWith('/')).ToList();
        if (entries.Count == 0) return null;
        // On the same disk, so that moving them afterwards can't fail halfway for lack of space.
        var folder = Path.Combine(Folders.Resumes, $".import-{Guid.NewGuid():N}");
        try
        {
            foreach (var entry in entries)
            {
                var name = entry.FullName[start.Length..];
                // The kind of file is in the upper half, for a zip made on a Mac or Linux.
                var isLink = ((entry.ExternalAttributes >> 16) & 0xF000) == 0xA000;
                if (isLink || !IsAllowed(name)) throw ForbiddenName;
                var target = Path.Combine(folder, Path.Combine(name.Split('/')));
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                entry.ExtractToFile(target);
            }
        }
        catch
        {
            if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
            throw;
        }
        return folder;
    }

    private void MoveResumes(string folder)
    {
        foreach (var source in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories))
        {
            var target = Path.Combine(Folders.Resumes, Path.GetRelativePath(folder, source));
            var place = Path.GetDirectoryName(target)!;
            // Before it's made, or a link in it could lead out of the folder.
            if (!StaysInside(place)) throw ForbiddenName;
            Directory.CreateDirectory(place);
            File.Move(source, target, overwrite: true);
        }
    }
}
