using System.Text.Json;

namespace CVScout.ResumeMaker;

/// <summary>What an agent wrote for a resume.</summary>
internal sealed record Content(Content.Line? Summary, IReadOnlyList<Content.Entry> Experience, IReadOnlyList<Content.Entry> Projects, IReadOnlyList<Content.SkillGroup> Skills)
{
    /// <param name="Sources">The sentences in the experience document that back this line, word for word.</param>
    public sealed record Line(string Text, IReadOnlyList<string> Sources);
    public sealed record Entry(string Name, IReadOnlyList<Line> Bullets);
    public sealed record SkillGroup(string Name, IReadOnlyList<string> Items);

    /// <summary>Reads the agent's JSON. A mistake in it is explained with its place, so that the agent can fix it.</summary>
    public static Content Read(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var resume = new Part(document.RootElement);
            return new(resume.Find("summary") is { } summary ? LineIn(summary) : null, Entries(resume.Find("experience")), Entries(resume.Find("projects")),
                resume["skills"].All(group => new SkillGroup(group["group"].Text, group["items"].All(item => item.Text))));
        }
        catch (JsonException)
        {
            throw Part.Mistake("it isn't valid JSON");
        }
    }

    private static Line LineIn(Part line) => new(line["text"].Text, line["sources"].All(source => source.Text));

    private static IReadOnlyList<Entry> Entries(Part? entries) =>
        entries?.All(entry => new Entry(entry["entry"].Text, entry["bullets"].All(LineIn))) ?? [];

    /// <summary>A value in the JSON that knows where it is.</summary>
    private sealed record Part(JsonElement Value, string Path = "")
    {
        public static Unusable Mistake(string problem) => new($"The resume isn't laid out as it should be: {problem}");

        private Unusable WrongKind => Mistake($"{Place} has the wrong kind of value");
        private string Place => Path == "" ? "the resume" : Path;
        private string Inside(string name) => Path == "" ? name : $"{Path}, {name}";

        /// <summary>null when it's left out.</summary>
        public Part? Find(string name)
        {
            if (Value.ValueKind != JsonValueKind.Object) throw WrongKind;
            return Value.TryGetProperty(name, out var part) && part.ValueKind != JsonValueKind.Null ? new(part, Inside(name)) : null;
        }

        public Part this[string name] => Find(name) ?? throw Mistake($"\"{name}\" is missing in {Place}");

        public string Text => Value.ValueKind == JsonValueKind.String ? Value.GetString()! : throw WrongKind;

        public IReadOnlyList<T> All<T>(Func<Part, T> read) =>
            Value.ValueKind == JsonValueKind.Array ? [.. Value.EnumerateArray().Select((item, i) => read(new(item, Inside($"number {i + 1}"))))] : throw WrongKind;
    }
}

/// <summary>A resume ready for layout, with the document's own names and dates.</summary>
internal sealed record ResumePage(IReadOnlyDictionary<string, string> Contact)
{
    public sealed record Entry(string Name, string Title = "", string Dates = "", string Link = "", string Gpa = "")
    {
        public Items<string> Bullets { get; init; } = [];
    }

    public sealed record SkillGroup(string Group, string Items);

    public string Summary { get; init; } = "";
    public Items<Entry> Experience { get; init; } = [];
    public Items<Entry> Projects { get; init; } = [];
    public Items<SkillGroup> Skills { get; init; } = [];
    public Items<Entry> Education { get; init; } = [];
}
