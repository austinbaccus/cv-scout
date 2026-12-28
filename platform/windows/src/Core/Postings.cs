using System.Globalization;
using System.Text;

namespace CVScout.Core;

/// <summary>What a posting looks like when a step hands it over.</summary>
public sealed record Posting(string Url, string Title)
{
    public string? Company { get; init; }
    public string? Location { get; init; }
    public Workplace? Workplace { get; init; }
    public int? PayMin { get; init; }
    public int? PayMax { get; init; }
    public string? Description { get; init; }
    public string? ApplyUrl { get; init; }
    public DateTimeOffset? PostedAt { get; init; }

    /// <summary>Remote, or in a place the user prefers. These jobs come first in the queue.</summary>
    public bool Preferred { get; init; }

    /// <summary>From 0 (probably not for the user) to 10, judged from the title. Better ones come first in the queue.</summary>
    public int Score { get; init; } = 1;

    /// <summary>Why this is a clear mismatch. null sends the job to review.</summary>
    public string? Rejection { get; init; }
}

/// <summary>
/// How web addresses are kept, so that the same posting always compares equal. These give the same results as the portable version's,
/// letter for letter: a job that came from there has to be recognized here.
/// </summary>
public static class WebAddress
{
    private static readonly HashSet<string> tracking =
        ["gh_src", "ref", "refid", "src", "source", "trk", "trackingid", "lever-source", "lever-origin", "fbclid", "gclid"];

    /// <summary>Sites that host job boards for many companies, where the company is the first part of the path.</summary>
    private static readonly string[] hostedBoards = [".greenhouse.io", ".lever.co", ".ashbyhq.com", ".workable.com", ".smartrecruiters.com"];

    /// <summary>Sites that list jobs from many companies.</summary>
    private static readonly string[] jobBoards =
    [
        ".builtin.com", ".dice.com", ".glassdoor.com", ".hiring.cafe", ".himalayas.app", ".indeed.com", ".joinhandshake.com", ".linkedin.com",
        ".monster.com", ".remoteok.com", ".remotive.com", ".simplyhired.com", ".usajobs.gov", ".wellfound.com", ".welcometothejungle.com",
        ".weworkremotely.com", ".workatastartup.com", ".ziprecruiter.com",
    ];

    /// <summary>The parts of an address, taken apart without judging or changing them.</summary>
    internal readonly record struct Parts(string Scheme, string Authority, string Path, string Query, string Fragment)
    {
        public static Parts Of(string url)
        {
            var (scheme, authority, rest) = ("", "", url);
            if (rest.IndexOf(':') is >= 0 and var colon && IsScheme(rest.AsSpan(0, colon))) (scheme, rest) = (rest[..colon].ToLowerInvariant(), rest[(colon + 1)..]);
            if (rest.StartsWith("//", StringComparison.Ordinal))
            {
                var end = rest.IndexOfAny(['/', '?', '#'], 2);
                if (end < 0) end = rest.Length;
                (authority, rest) = (rest[2..end], rest[end..]);
            }
            (rest, var fragment) = Halves(rest, '#');
            (rest, var query) = Halves(rest, '?');
            return new(scheme, authority, rest, query, fragment);
        }

        /// <summary>The name of the server, without a user or port.</summary>
        public string Host
        {
            get
            {
                var name = Authority[(Authority.LastIndexOf('@') + 1)..];
                if (name.StartsWith('[') && name.IndexOf(']') is > 0 and var end) return name[1..end].ToLowerInvariant();
                return Halves(name, ':').Before.ToLowerInvariant();
            }
        }

        public static bool IsScheme(ReadOnlySpan<char> text) =>
            !text.IsEmpty && char.IsAsciiLetter(text[0]) && !text.ContainsAnyExcept(schemeLetters);

        private static readonly System.Buffers.SearchValues<char> schemeLetters =
            System.Buffers.SearchValues.Create("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+-.");
    }

    private static (string Before, string After) Halves(string text, char mark) =>
        text.IndexOf(mark) is >= 0 and var place ? (text[..place], text[(place + 1)..]) : (text, "");

    /// <summary>A web address in one canonical form.</summary>
    public static string Clean(string raw)
    {
        var url = raw.Trim().Replace("\t", "").Replace("\r", "").Replace("\n", "");
        if (!StartsWithScheme(url) || StartsWithPort(url)) url = $"https://{url}";
        var parts = Parts.Of(url);
        if (parts.Scheme is not ("http" or "https") || !parts.Host.Contains('.')) throw new Problem($"Not a web address: {url}");
        if (parts.Authority.LastIndexOf('@') is >= 0 and var at && parts.Authority.AsSpan(0, at).ContainsAnyExcept(':'))
            throw new Problem("A web address can't contain a user name or password");
        var query = string.Join('&',
            from pair in parts.Query.Split('&', StringSplitOptions.RemoveEmptyEntries)
            let halves = Halves(pair, '=')
            let name = Decoded(halves.Before)
            where !IsTracking(name)
            select $"{Encoded(name)}={Encoded(Decoded(halves.After))}");
        // Some sites route on the fragment ("#/job/123"), so only plain anchors are dropped.
        var fragment = parts.Fragment.Contains('/') ? $"#{parts.Fragment}" : "";
        return $"{parts.Scheme}://{parts.Authority.ToLowerInvariant()}{parts.Path.TrimEnd('/')}{(query == "" ? "" : $"?{query}")}{fragment}";
    }

    /// <summary>null if it isn't a web address.</summary>
    internal static string? CleanOrNull(string raw)
    {
        try { return Clean(raw); } catch (Problem) { return null; }
    }

    private static bool StartsWithScheme(string url) => url.IndexOf(':') is >= 0 and var colon && Parts.IsScheme(url.AsSpan(0, colon));

    /// <summary>"localhost:8080" looks like a scheme, but isn't one.</summary>
    private static bool StartsWithPort(string url)
    {
        var host = Halves(url, '/').Before;
        return host.LastIndexOf(':') is > 0 and var colon && colon + 1 < host.Length && host.Skip(colon + 1).All(char.IsAsciiDigit);
    }

    private static bool IsTracking(string name)
    {
        name = name.ToLowerInvariant();
        return tracking.Contains(name) || (name.StartsWith("utm_", StringComparison.Ordinal) && name.Length > 4 && name[4..].EnumerateRunes().All(TextHelpers.IsWord));
    }

    private static string Decoded(string text)
    {
        var from = Encoding.UTF8.GetBytes(text);
        var bytes = new List<byte>(from.Length);
        for (var i = 0; i < from.Length; i++)
        {
            if (from[i] == '%' && i + 2 < from.Length
                && byte.TryParse(from.AsSpan(i + 1, 2), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var value))
            {
                bytes.Add(value);
                i += 2;
            }
            else
            {
                bytes.Add(from[i] == '+' ? (byte)' ' : from[i]);
            }
        }
        return Encoding.UTF8.GetString([.. bytes]);
    }

    private static string Encoded(string text)
    {
        var encoded = new StringBuilder();
        foreach (var value in Encoding.UTF8.GetBytes(text))
        {
            var letter = (char)value;
            if (char.IsAsciiLetterOrDigit(letter) || letter is '_' or '.' or '-' or '~') encoded.Append(letter);
            else if (letter == ' ') encoded.Append('+');
            else encoded.Append(CultureInfo.InvariantCulture, $"%{value:X2}");
        }
        return encoded.ToString();
    }

    /// <summary>A company's name, guessed from the address of its job site.</summary>
    public static string Name(string url)
    {
        var parts = Parts.Of(url);
        var first = parts.Path.Split('/', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
        var word = first is not null && hostedBoards.Any(board => parts.Host.EndsWith(board, StringComparison.Ordinal))
            ? first
            : parts.Host.Split('.').FirstOrDefault(part => part is not ("www" or "jobs" or "careers" or "apply")) ?? url;
        // Several marks in a row become one space.
        var name = new StringBuilder();
        foreach (var letter in word)
        {
            var isMark = letter is '-' or '_' or '%' or '.';
            if (!isMark) name.Append(letter);
            else if (name.Length == 0 || name[^1] != ' ') name.Append(' ');
        }
        if (word.Any(char.IsUpper)) return name.ToString();
        // Every letter that follows something else than a letter becomes a capital.
        for (var i = 0; i < name.Length; i++)
            if (i == 0 || !char.IsLetter(name[i - 1])) name[i] = char.ToUpperInvariant(name[i]);
        return name.ToString();
    }

    /// <summary>A best guess at whether a site is one company's or a job board. The user can change it.</summary>
    public static SourceKind Kind(string url)
    {
        var host = Parts.Of(url).Host;
        // careers.linkedin.com is where LinkedIn itself hires.
        if (host.StartsWith("careers.", StringComparison.Ordinal)) return SourceKind.Company;
        return jobBoards.Any(board => $".{host}".EndsWith(board, StringComparison.Ordinal)) ? SourceKind.Board : SourceKind.Company;
    }
}

internal static class Fingerprint
{
    private static readonly HashSet<string> companyForms = ["inc", "llc", "ltd", "corp", "corporation", "co", "company", "gmbh", "plc"];

    /// <summary>The same for one job at two addresses.</summary>
    public static string Of(string company, string title, string? location) =>
        string.Join('|', new[] { WithoutForm(company), title, location ?? "" }.Select(text => text.ToLowerInvariant().Words(alsoKept: "+#")));

    /// <summary>"Acme, Inc." is "Acme".</summary>
    private static string WithoutForm(string company)
    {
        var name = company.Trim();
        var space = name.Length - 1;
        while (space >= 0 && !char.IsWhiteSpace(name[space])) space--;
        if (space < 0) return name;
        var form = name[(space + 1)..].ToLowerInvariant();
        if (form.EndsWith('.')) form = form[..^1];
        if (!companyForms.Contains(form)) return name;
        var rest = name[..space].TrimEnd();
        return rest.EndsWith(',') || rest.EndsWith('.') ? rest[..^1] : rest;
    }
}
