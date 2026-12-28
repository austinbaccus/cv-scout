using System.Text.Json.Serialization;

namespace CVScout.Core;

/// <summary>The documents about the person using this app. Agents can change them, and every version is kept.</summary>
public enum PersonalDocument
{
    [JsonStringEnumMemberName("experience")] Experience,
    [JsonStringEnumMemberName("application-answers")] ApplicationAnswers,
    [JsonStringEnumMemberName("relevant-jobs")] RelevantJobs,
}

public sealed record DocumentVersion(long Version, string Note, DateTimeOffset SavedAt, int Characters);

/// <summary>What an agent has to do for one step.</summary>
public sealed record Instructions(string Name, string Description, int Order, string Text)
{
    /// <summary>In front of a command's name where it's listed next to those of other programs.</summary>
    public const string Prefix = "cv-";
}

/// <summary>How the experience document is laid out. The resume maker reads it, and can't make any resume without these parts.</summary>
internal static class ExperienceLayout
{
    private static readonly string[] sections = ["Contact", "Professional experience", "Education and university work", "Projects", "Skills"];
    private static readonly string[] contactFields = ["Name", "Email", "Phone", "Location"];

    private static Dictionary<string, List<string>> Parts(string text)
    {
        var found = new Dictionary<string, List<string>>();
        List<string>? part = null;
        foreach (var line in text.Split('\n'))
        {
            if (line.StartsWith("## ", StringComparison.Ordinal) && line.Length > 3) found[line[3..]] = part = [];
            else part?.Add(line);
        }
        return found;
    }

    public static Dictionary<string, string> Contact(string text)
    {
        var found = new Dictionary<string, string>();
        foreach (var line in Parts(text).GetValueOrDefault("Contact") ?? [])
            if (line.Split('|') is ["", var name, var value, ""] && name.OrNull() is { } field && value.OrNull() is { } said) found[field] = said;
        return found;
    }

    public static Items<string> Problems(string text)
    {
        var (parts, contact) = (Parts(text), Contact(text));
        var problems = sections.Where(name => !parts.ContainsKey(name)).Select(name => $"there is no \"## {name}\" section");
        if (parts.ContainsKey("Contact"))
            problems = problems.Concat(contactFields.Where(name => !contact.ContainsKey(name))
                .Select(name => $"the Contact table has no \"| {name} | ... |\" row"));
        return problems.ToItems();
    }
}

public sealed partial class Store
{
    private const int LongestDocument = 200_000;

    private static readonly PersonalDocument[] personalDocuments = Enum.GetValues<PersonalDocument>();

    /// <summary>Documents that are the same for everybody, such as job-fit. They're files that come with the app.</summary>
    private Items<string> SharedDocuments() => MarkdownFiles("docs").Where(name => Wire.Find<PersonalDocument>(name) is null).ToItems();

    /// <summary>Their names, without the ending.</summary>
    private Items<string> MarkdownFiles(string folder)
    {
        var path = Path.Combine(Folders.Shared, folder);
        return Directory.Exists(path) ? Directory.EnumerateFiles(path, "*.md").Select(file => Path.GetFileNameWithoutExtension(file)).ToItems() : [];
    }

    private string SharedText(string folder, string name) => File.ReadAllText(Path.Combine(Folders.Shared, folder, $"{name}.md")).ReplaceLineEndings("\n");

    /// <summary>Every document there is. One of the user's own is missing until it's written.</summary>
    public Items<string> DocumentNames()
    {
        var missing = MissingDocuments();
        return personalDocuments.Where(document => !missing.Contains(document)).Select(document => document.Name()).Concat(SharedDocuments())
            .Order(StringComparer.Ordinal).ToItems();
    }

    /// <summary>What still has to be written before the other steps can run.</summary>
    public Items<PersonalDocument> MissingDocuments() => Database.Read(MissingDocuments);

    public Items<PersonalDocument> MissingDocuments(Db db)
    {
        var written = db.All("SELECT DISTINCT name FROM document_versions", row => row.Text("name"));
        return personalDocuments.Where(document => !written.Contains(document.Name())).ToItems();
    }

    /// <summary>A document by its name, as agents ask for it.</summary>
    public string Document(string name, long? version = null)
    {
        if (Wire.Find<PersonalDocument>(name) is { } personal) return Document(personal, version);
        if (!SharedDocuments().Contains(name)) throw new Problem($"No such document. There are: {string.Join(", ", DocumentNames())}");
        if (version is not null) throw new Problem("Only the person's own documents have versions");
        return SharedText("docs", name);
    }

    public string Document(PersonalDocument document, long? version = null) => Database.Read(db =>
        version is null
            ? Document(db, document)
            : db.Text("SELECT text FROM document_versions WHERE name = $name AND id = $id", ("name", document.Name()), ("id", version))
                ?? throw new Problem($"\"{document.Name()}\" has no version {version}"));

    private static string? FindDocument(Db db, PersonalDocument document) =>
        db.Text("SELECT text FROM document_versions WHERE name = $name ORDER BY id DESC LIMIT 1", ("name", document.Name()));

    /// <summary>The current text.</summary>
    public string Document(Db db, PersonalDocument document) => FindDocument(db, document) ?? throw new Problem(
        $"\"{document.Name()}\" hasn't been written yet. If the user is here, offer to write it with them: call"
        + " get_instructions(\"set-up\"). If nobody is here, say in your report that the set-up isn't finished, and stop");

    /// <summary>Newest first. The first one is the current text.</summary>
    public Items<DocumentVersion> DocumentVersions(PersonalDocument document) => Database.Read(db => db.All(
        "SELECT id, note, saved_at, length(text) AS characters FROM document_versions WHERE name = $name ORDER BY id DESC LIMIT 50",
        row => new DocumentVersion(row.Id("id"), row.Text("note"), row.Time("saved_at"), row.Number("characters")), ("name", document.Name())));

    /// <summary>Write or replace a whole document.</summary>
    public DocumentVersion SaveDocument(PersonalDocument document, string text, string note = "") =>
        Database.Write(db => AddVersion(db, document, text, note));

    /// <summary>Replace one passage, which has to occur exactly once.</summary>
    public DocumentVersion EditDocument(PersonalDocument document, string old, string with, string note = "") => Database.Write(db =>
    {
        var text = Document(db, document);
        return (old == "" ? 0 : text.Split(old).Length - 1) switch
        {
            0 => throw new Problem("old_text isn't in the document. Copy it exactly as read_document gives it"),
            1 => AddVersion(db, document, text.Replace(old, with), note),
            var count => throw new Problem($"old_text is in the document {count} times. Include more of the text around it"),
        };
    });

    /// <summary>Write a whole document as part of a bigger change. The same text again doesn't make a new version.</summary>
    private void ReplaceDocument(Db db, PersonalDocument document, string text, string note)
    {
        if (FindDocument(db, document) != text) AddVersion(db, document, text, note);
    }

    private DocumentVersion AddVersion(Db db, PersonalDocument document, string given, string note)
    {
        var text = (given.Replace("\r\n", "\n").OrNull() ?? throw new Problem("The document can't be empty")) + "\n";
        if (text.Contains('\0')) throw new Problem("The document has characters that can't be saved");
        var characters = text.EnumerateRunes().Count();
        if (characters > LongestDocument) throw new Problem($"The document can have at most {LongestDocument.Grouped()} characters");
        var problems = document == PersonalDocument.Experience ? ExperienceLayout.Problems(text) : [];
        if (problems.Count > 0) throw new Problem($"Nothing was saved. The resume maker couldn't read this: {string.Join("; ", problems)}");
        var now = Now;
        db.Run("INSERT INTO document_versions (name, text, note, saved_at) VALUES ($name, $text, $note, $now)",
            ("name", document.Name()), ("text", text), ("note", note.Trim()), ("now", now));
        return new(db.LastId, note.Trim(), now, characters);
    }

    /// <summary>The user's name, as it is on their resumes.</summary>
    private static string PersonName(Db db) =>
        FindDocument(db, PersonalDocument.Experience) is { } text ? ExperienceLayout.Contact(text).GetValueOrDefault("Name", "") : "";

    // Instructions for agents

    /// <summary>The steps an agent can do, in the order they're meant to run.</summary>
    public Items<Instructions> Instructions() => MarkdownFiles("instructions").Select(name =>
    {
        // The first part, between two lines of dashes, has facts such as "order: 1".
        var parts = SharedText("instructions", name).Split("---\n", 3);
        var facts = parts[1].Split('\n').Select(line => line.Split(": ", 2)).Where(fact => fact.Length == 2).ToDictionary(fact => fact[0], fact => fact[1]);
        return new Instructions(
            name, facts.GetValueOrDefault("description", ""), int.TryParse(facts.GetValueOrDefault("order"), out var order) ? order : int.MaxValue,
            parts[2].Trim());
    }).OrderBy(step => step.Order).ThenBy(step => step.Name, StringComparer.Ordinal).ToItems();

    /// <summary>Claude Code's names for the tools that send or change email, with * for any text.</summary>
    public Items<string> BlockedEmailTools() =>
        File.ReadAllLines(Path.Combine(Folders.Shared, "instructions", "blocked-email-tools.txt")).Where(line => line.Length > 0).ToItems();

    /// <summary>"/cv-rate-jobs" works like "rate-jobs".</summary>
    public Instructions Instructions(string name)
    {
        var all = Instructions();
        name = name.Trim().TrimStart('/');
        if (name.StartsWith(Core.Instructions.Prefix, StringComparison.Ordinal)) name = name[Core.Instructions.Prefix.Length..];
        return all.FirstOrDefault(step => step.Name == name)
            ?? throw new Problem($"No such command. There are: {string.Join(", ", all.Select(step => step.Name))}");
    }
}
