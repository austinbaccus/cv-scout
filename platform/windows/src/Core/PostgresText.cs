using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace CVScout.Core;

/// <summary>How PostgreSQL writes values in the files of Export everything, which are made with its COPY command. See shared/data-file.md.</summary>
internal static partial class PostgresText
{
    public sealed class Damaged(string reason) : Exception(reason);

    /// <summary>The rows of a table, one per line.</summary>
    public static IEnumerable<string> Lines(Stream table, string name)
    {
        using var reader = new StreamReader(table, new UTF8Encoding(false, throwOnInvalidBytes: true), detectEncodingFromByteOrderMarks: false);
        var line = new StringBuilder();
        var buffer = new char[1 << 16];
        while (Read(reader, buffer) is > 0 and var count)
        {
            var rest = buffer.AsMemory(0, count);
            while (rest.Span.IndexOf('\n') is >= 0 and var end)
            {
                line.Append(rest[..end]);
                yield return line.ToString();
                line.Clear();
                rest = rest[(end + 1)..];
            }
            line.Append(rest);
        }
        if (line.Length > 0) throw new Damaged($"{name} ends in the middle of a row");
    }

    private static int Read(StreamReader reader, char[] buffer)
    {
        try { return reader.Read(buffer); } catch (DecoderFallbackException) { throw new Damaged("a value isn't text"); }
    }

    /// <summary>One line of a table. A missing value is null.</summary>
    public static string?[] Fields(string line) => [.. line.Split('\t').Select(Field)];

    private static string? Field(string written)
    {
        if (written == @"\N") return null;
        if (!written.Contains('\\')) return written;
        var text = new StringBuilder(written.Length);
        for (var i = 0; i < written.Length; i++)
        {
            if (written[i] != '\\')
            {
                text.Append(written[i]);
                continue;
            }
            if (++i == written.Length) throw new Damaged("a value ends in the middle");
            text.Append(written[i] switch { 'n' => '\n', 't' => '\t', 'r' => '\r', 'b' => '\b', 'f' => '\f', 'v' => '\v', var other => other });
        }
        return text.ToString();
    }

    public static string Line(IEnumerable<string?> fields) =>
        string.Join('\t', fields.Select(field => field?.Replace(@"\", @"\\").Replace("\n", @"\n").Replace("\t", @"\t").Replace("\r", @"\r") ?? @"\N")) + "\n";

    [GeneratedRegex(@"^([0-9]{4})-([0-9]{2})-([0-9]{2})[ T]([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.([0-9]{1,6}))?(?:Z|([+\-])([0-9]{2})(?::?([0-9]{2}))?(?::?([0-9]{2}))?)\z")]
    private static partial Regex Written { get; }

    /// <summary>Such as "2026-12-25 04:52:00.123456+00", or with a T and an offset like +05:30, or Z.</summary>
    public static DateTimeOffset? Time(string text)
    {
        if (Written.Match(text) is not { Success: true } match) return null;
        int Part(int group) => match.Groups[group] is { Success: true, Value: var digits } ? int.Parse(digits, CultureInfo.InvariantCulture) : 0;
        try
        {
            var offset = new TimeSpan(Part(9), Part(10), Part(11));
            var fraction = match.Groups[7].Value.PadRight(6, '0');
            return new DateTimeOffset(Part(1), Part(2), Part(3), 0, 0, 0, TimeSpan.Zero) + new TimeSpan(Part(4), Part(5), Part(6))
                + TimeSpan.FromMicroseconds(int.Parse(fraction, CultureInfo.InvariantCulture)) - (match.Groups[8].Value == "-" ? -offset : offset);
        }
        catch (ArgumentOutOfRangeException)
        {
            return null;
        }
    }

    public static string Write(DateTimeOffset time)
    {
        var text = time.UtcDateTime.ToString("yyyy-MM-dd HH:mm:ss.ffffff", CultureInfo.InvariantCulture);
        return (text.EndsWith(".000000", StringComparison.Ordinal) ? text[..^7] : text) + "+00";
    }

    /// <summary>Such as {remote,"New York, NY"}.</summary>
    public static Items<string> List(string text)
    {
        if (text is not ['{', .. var inside, '}']) throw new Damaged("a list is written wrongly");
        var items = new List<string>();
        var item = new StringBuilder();
        var (isQuoted, isEscaped, hasItem) = (false, false, false);
        foreach (var letter in inside)
        {
            if (letter == ',' && !isQuoted && !isEscaped)
            {
                items.Add(item.ToString());
                item.Clear();
                continue;
            }
            hasItem = true;
            if (isEscaped || letter is not ('\\' or '"')) item.Append(letter);
            else if (letter == '"') isQuoted = !isQuoted;
            isEscaped = !isEscaped && letter == '\\';
        }
        if (isQuoted || isEscaped) throw new Damaged("a list is written wrongly");
        if (hasItem) items.Add(item.ToString());
        return items.ToItems();
    }

    public static string Write(IEnumerable<string> list) =>
        "{" + string.Join(',', list.Select(item => $"\"{item.Replace(@"\", @"\\").Replace("\"", "\\\"")}\"")) + "}";
}
