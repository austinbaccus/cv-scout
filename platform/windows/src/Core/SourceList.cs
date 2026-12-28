using System.Globalization;

namespace CVScout.Core;

/// <summary>How the Sources page tells, sorts and filters what it shows.</summary>
public static class SourceList
{
    extension(Source source)
    {
        /// <summary>Whether the finder still has to get to this site.</summary>
        public bool AwaitsFinder =>
            source.Enabled && source.Reader != SourceReader.Agent
            && (source.Reader == SourceReader.Detect || source.CheckRequested || source.LastCheckedAt is null);

        public string ReadBy => source switch
        {
            { Reader: SourceReader.Detect } => "Finding out",
            { Reader: SourceReader.Agent } or { Feed: null or "" } => "AI agent",
            { Feed: "smartrecruiters" } => "SmartRecruiters feed",
            { Feed: var feed } => $"{char.ToUpperInvariant(feed[0])}{feed[1..]} feed",
        };

        public string KindName => source.Kind == SourceKind.Company ? "Company" : "Job board";

        /// <summary>The address without what every address has.</summary>
        public string ShortUrl => start.Replace(source.Url, "");
    }

    private static readonly System.Text.RegularExpressions.Regex start = Pattern.Loose(@"^https?://(www\.)?");
}

public sealed record SourceFilter(string Search = "", SourceKind? Kind = null, string? ReadBy = null, string? Industry = null)
{
    public Items<Source> Of(IEnumerable<Source> sources)
    {
        var words = Search.Trim().ToLowerInvariant();
        return sources.Where(source =>
            (Kind is null || source.Kind == Kind) && (ReadBy is null || source.ReadBy == ReadBy) && (Industry is null || source.Industry == Industry)
            && $"{source.Name} {source.Url}".ToLowerInvariant().Contains(words)).ToItems();
    }

    /// <summary>The last site of a kind can change while its filter is on. Then the filter no longer applies.</summary>
    public SourceFilter Without(IReadOnlyCollection<Source> sources) => this with
    {
        ReadBy = sources.Any(source => source.ReadBy == ReadBy) ? ReadBy : null,
        Industry = sources.Any(source => source.Industry == Industry) ? Industry : null,
    };
}

public enum SourceColumn { Name, Kind, Industry, ReadBy, Checked, Matches }

/// <summary>Sorts sites by one column. Those without an industry or a date stay at the bottom either way.</summary>
public sealed record SourceOrder(SourceColumn Column, bool IsDescending) : IComparer<Source>
{
    /// <summary>Text starts from A. Dates and counts start from the newest and the most.</summary>
    public SourceOrder(SourceColumn column) : this(column, column is SourceColumn.Checked or SourceColumn.Matches) { }

    /// <summary>After a click on a column's title: another column, or the same one the other way around.</summary>
    public SourceOrder Clicked(SourceColumn column) => column == Column ? this with { IsDescending = !IsDescending } : new(column);

    public int Compare(Source? a, Source? b)
    {
        if (a is null || b is null) return (a is null).CompareTo(b is null);
        var result = Column switch
        {
            SourceColumn.Name => Directed(Text(a.Name, b.Name)),
            SourceColumn.Kind => Directed(Text(a.KindName, b.KindName)),
            SourceColumn.ReadBy => Directed(Text(a.ReadBy, b.ReadBy)),
            SourceColumn.Matches => Directed(a.OpenJobs.CompareTo(b.OpenJobs)),
            SourceColumn.Industry => a.Industry is { } x && b.Industry is { } y ? Directed(Text(x, y)) : (a.Industry is null).CompareTo(b.Industry is null),
            _ => a.LastCheckedAt is { } x && b.LastCheckedAt is { } y
                ? Directed(x.CompareTo(y)) : (a.LastCheckedAt is null).CompareTo(b.LastCheckedAt is null),
        };
        return result != 0 ? result : Column == SourceColumn.Name ? a.Id.CompareTo(b.Id) : Text(a.Name, b.Name);
    }

    private int Directed(int result) => IsDescending ? -result : result;

    private static int Text(string a, string b) =>
        CultureInfo.InvariantCulture.CompareInfo.Compare(a, b, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace);
}
