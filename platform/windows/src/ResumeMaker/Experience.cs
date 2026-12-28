using System.Text.RegularExpressions;

namespace CVScout.ResumeMaker;

/// <summary>Why a resume can't be made at all. The message is for the agent that wrote it.</summary>
internal sealed class Unusable(string message) : Exception(message);

internal enum EntryKind { Job, Project }

/// <summary>
/// The experience document: the only source for what a resume may say.
///
/// Its layout is fixed by the headings it uses: "### Organization: Title (dates)" for jobs and education, and "**Name** (link)" for
/// projects. Names, titles, dates and contact details on a resume always come from here, never from an agent.
/// </summary>
internal sealed class Experience
{
    public sealed record Entry(string Name, string Title = "", string Dates = "", string Link = "", string Text = "")
    {
        public string Heading => Name + (Title == "" ? "" : $": {Title}") + (Dates == "" ? "" : $" ({Dates})");
    }

    public IReadOnlyDictionary<string, string> Contact { get; }
    public IReadOnlyList<Entry> Education { get; }
    public IReadOnlyList<Entry> Jobs { get; }
    public IReadOnlyList<Entry> Projects { get; }
    public string Skills { get; }

    /// <summary>Everything that may be used on a resume.</summary>
    public string Text { get; }

    /// <summary>Background for interviews. The document says to keep it off resumes.</summary>
    private static readonly Regex notForResumes = Pattern.Exact("^(Rules for using this document|How .+ works with AI|Open questions)$");

    /// <summary>
    /// Entries under Education with one of these as their title go in the resume's Education section. The rest there are jobs, such as a
    /// teaching assistant.
    /// </summary>
    private static readonly Regex degree = Pattern.Exact(
        @"^((A|B|M)\.? ?(A|S|Ed|Eng|F\.?A|B\.?A|S\.?N|S\.?W|P\.?H)\b|(Ph|Ed|Pharm)\.? ?D\b|(J|M)\.? ?D\b|GED\b"
            + "|(Associate|Bachelor|Master|Doctor)('s|s)?( of| in| degree|$)|(High school )?diploma|Certificate|Certification|Licen[sc]e)");

    private static readonly Regex contactRow = Pattern.Exact(@"^\| ([^|]+?) \| ([^|]+?) \|$", byLine: true);
    private static readonly Regex headingWithDates = Pattern.Exact(@"^(.*?)(?: \(([^()]*\d{4}[^()]*)\))?$");

    /// <summary>A project's first line. An asterisk in a name is written as \*.</summary>
    private static readonly Regex projectName = Pattern.Exact(@"^\*\*((?:\\\*|[^*\n])+)\*\*(?: \([^\n]*\))?\s*$");
    private static readonly Regex address = Pattern.Exact(@"https?://[^\s)]+");

    public Experience(string markdown)
    {
        var parts = Parts(markdown.ReplaceLineEndings("\n"), "##");
        var sections = parts.DistinctBy(part => part.Heading).ToDictionary(part => part.Heading, part => part.Body);
        string Section(string name) => sections.GetValueOrDefault(name) ?? throw Unreadable($"The experience document has no \"{name}\" section");

        var contact = new Dictionary<string, string>();
        foreach (Match row in contactRow.Matches(Section("Contact")))
        {
            var (key, value) = (row.Groups[1].Value, row.Groups[2].Value);
            // "sam@example.com (for all applications)" is an address with a note.
            contact[key] = key == "Phone" ? value : value.Split(" (")[0];
        }
        var jobs = Parts(Section("Professional experience"), "###").Select(EntryUnder);
        var schooling = Parts(Section("Education and university work"), "###").Select(EntryUnder).ToLookup(entry => degree.IsMatch(entry.Title));
        Projects = ProjectsIn(Section("Projects"));
        Skills = Section("Skills");
        foreach (var needed in new[] { "Name", "Email", "Phone", "Location" })
            if (!contact.ContainsKey(needed)) throw Unreadable($"The experience document has no \"{needed}\" under Contact");
        Contact = contact;
        Education = [.. schooling[true]];
        Jobs = [.. jobs, .. schooling[false]];
        Text = string.Join('\n', parts.Where(part => !notForResumes.IsMatch(part.Heading)).Select(part => part.Body));
    }

    private static Unusable Unreadable(string problem) => new($"{problem}. The user has to fix this, not the resume");

    /// <summary>The entry with this name. Its full heading works too.</summary>
    public Entry? Find(EntryKind kind, string name)
    {
        var wanted = Plain(name);
        return (kind == EntryKind.Job ? Jobs : Projects).FirstOrDefault(entry =>
            new[] { entry.Name, $"{entry.Name}: {entry.Title}", entry.Heading }.Contains(wanted, StringComparer.OrdinalIgnoreCase));
    }

    // Reading Markdown

    private static readonly Regex link = Pattern.Exact(@"\[([^\]]+)\]\([^)]+\)");
    private static readonly Regex listMark = Pattern.Exact(@"^\s*(?:[-*]|\d+\.)\s+", byLine: true);
    private static readonly Regex marks = Pattern.Exact(@"\*\*|`|\\(?=[*_])");

    /// <summary>Text without Markdown marks, on one line.</summary>
    public static string Plain(string markdown) =>
        marks.Replace(listMark.Replace(link.Replace(markdown, "$1"), ""), "").Replace('’', '\'').Replace('“', '"').Replace('”', '"').SingleSpaced();

    /// <summary>The parts of a text under each heading of one level.</summary>
    private static List<(string Heading, string Body)> Parts(string text, string mark)
    {
        var parts = new List<(string Heading, List<string> Lines)>();
        foreach (var line in text.Split('\n'))
        {
            if (line.StartsWith($"{mark} ", StringComparison.Ordinal) && line.Length > mark.Length + 1) parts.Add((line[(mark.Length + 1)..].Trim(), []));
            else if (parts.Count > 0) parts[^1].Lines.Add(line);
        }
        return [.. parts.Select(part => (part.Heading, string.Join('\n', part.Lines)))];
    }

    private static Entry EntryUnder((string Heading, string Body) part)
    {
        var match = headingWithDates.Match(Plain(part.Heading));
        var halves = match.Groups[1].Value.Split(": ", 2);
        return new(halves[0], halves.ElementAtOrDefault(1) ?? "", match.Groups[2].Value, Text: part.Body);
    }

    private static List<Entry> ProjectsIn(string body)
    {
        var projects = new List<Entry>();
        var isInside = false;
        foreach (var line in body.Split('\n'))
        {
            if (projectName.Match(line) is { Success: true } name)
            {
                projects.Add(new(Plain(name.Groups[1].Value), Link: address.Match(line).Value));
                isInside = true;
            }
            else if (line.StartsWith("### ", StringComparison.Ordinal))
            {
                isInside = false;
            }
            else if (isInside)
            {
                projects[^1] = projects[^1] with { Text = $"{projects[^1].Text}{line}\n" };
            }
        }
        return projects;
    }
}
