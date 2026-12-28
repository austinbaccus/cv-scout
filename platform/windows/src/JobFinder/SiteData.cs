using System.Text.Json;

namespace CVScout.JobFinder;

/// <summary>Data from a job site, read without counting on anything: whatever is missing or of another kind is null or empty.</summary>
internal readonly struct SiteData(JsonElement value)
{
    /// <summary>null if it isn't JSON.</summary>
    public static SiteData? Parse(byte[] data)
    {
        try { return new(JsonSerializer.Deserialize<JsonElement>(data)); } catch (JsonException) { return null; }
    }

    public SiteData this[string name] => value.ValueKind == JsonValueKind.Object && value.TryGetProperty(name, out var part) ? new(part) : default;

    /// <summary>null when there's nothing but space.</summary>
    public string? Text => value.ValueKind == JsonValueKind.String ? value.GetString()!.OrNull() : null;

    /// <summary>The parts of a list, or none.</summary>
    public IEnumerable<SiteData> Items => IsList ? value.EnumerateArray().Select(item => new SiteData(item)) : [];

    public bool IsList => value.ValueKind == JsonValueKind.Array;

    /// <summary>The names and values of an object.</summary>
    public IEnumerable<(string Name, SiteData Value)> Fields =>
        value.ValueKind == JsonValueKind.Object ? value.EnumerateObject().Select(part => (part.Name, new SiteData(part.Value))) : [];

    public double? Number => value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out var number) ? number : null;

    /// <summary>A whole number, with what's after the point left out. Amounts that can't be meant are null.</summary>
    public long? Whole => Number is { } number && Math.Abs(number) < 1e15 ? (long)number : null;

    public bool IsTrue => value.ValueKind == JsonValueKind.True;
    public bool IsFalse => value.ValueKind == JsonValueKind.False;

    /// <summary>An id, which some sites write as a number and others as text.</summary>
    public string? Id => Text ?? Whole?.ToString(System.Globalization.CultureInfo.InvariantCulture);

    /// <summary>For what a posting can't do without.</summary>
    public string Needed(string name) => this[name].Text ?? throw new SiteProblem($"The site sent a posting without its {name}");

    public IEnumerable<SiteData> NeededList(string name) => this[name].IsList ? this[name].Items : throw new SiteProblem("The site sent something unexpected");
}
