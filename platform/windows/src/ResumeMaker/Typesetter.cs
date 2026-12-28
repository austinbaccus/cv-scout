using HarfBuzzSharp;

namespace CVScout.ResumeMaker;

/// <summary>A font file with what a PDF needs to know about it. Fonts never change, so any thread may use them.</summary>
internal sealed class ResumeFont
{
    // Some software can't read letters that are drawn as one, such as "fi".
    private static readonly Feature[] features = [new(new Tag('l', 'i', 'g', 'a'), 0), new(new Tag('c', 'l', 'i', 'g'), 0)];

    private readonly Font font;

    public ResumeFont(string file)
    {
        Name = Path.GetFileNameWithoutExtension(file);
        using var blob = Blob.FromFile(file);
        using var face = new Face(blob, 0);
        using (var outlines = face.ReferenceTable(new Tag('C', 'F', 'F', ' '))) Outlines = outlines.AsSpan().ToArray();
        UnitsPerEm = face.UnitsPerEm;
        font = new(face);
        font.SetScale(UnitsPerEm, UnitsPerEm);
        font.SetFunctionsOpenType();
        CapHeight = Metric(OpenTypeMetricsTag.CapHeight);
        Ascender = Metric(OpenTypeMetricsTag.HorizontalAscender);
        Descender = Metric(OpenTypeMetricsTag.HorizontalDescender);
    }

    public string Name { get; }

    /// <summary>The font's CFF table, which has the shape of each glyph.</summary>
    public byte[] Outlines { get; }
    public int UnitsPerEm { get; }

    /// <summary>In the font's units, like all sizes here.</summary>
    public int CapHeight { get; }
    public int Ascender { get; }
    public int Descender { get; }

    /// <summary>The height of a capital, as a part of the font's size.</summary>
    public double CapitalPart => (double)CapHeight / UnitsPerEm;

    private int Metric(OpenTypeMetricsTag tag) =>
        font.OpenTypeMetrics.TryGetPosition(tag, out var value) ? value : throw new InvalidDataException("The resume's font has no metrics");

    public int WidthOf(uint glyph) => font.GetHorizontalGlyphAdvance(glyph);

    /// <param name="Advance">How far the next glyph is. Pairs such as "AV" are closer together than their widths say.</param>
    /// <param name="Text">What it stands for. Empty for the rest of the glyphs that make up one letter.</param>
    public readonly record struct Glyph(uint Id, int Advance, int Offset, string Text);

    public Glyph[] Shape(string text)
    {
        using var buffer = new HarfBuzzSharp.Buffer();
        buffer.AddUtf16(text);
        buffer.GuessSegmentProperties();
        font.Shape(buffer, features);
        var (infos, positions) = (buffer.GlyphInfos, buffer.GlyphPositions);
        // Each glyph's cluster is the place of its first letter.
        var starts = infos.Select(info => (int)info.Cluster).Append(text.Length).Distinct().Order().ToArray();
        var seen = new HashSet<uint>();
        return [.. infos.Zip(positions, (info, position) =>
        {
            var start = (int)info.Cluster;
            var end = starts[Array.BinarySearch(starts, start) + 1];
            return new Glyph(info.Codepoint, position.XAdvance, position.XOffset, seen.Add(info.Cluster) ? text[start..end] : "");
        })];
    }
}

/// <summary>Measures text and splits it into lines.</summary>
/// <param name="fonts">The folder with the resume's fonts.</param>
internal sealed class Typesetter(string fonts)
{
    public ResumeFont Regular { get; } = new(Path.Combine(fonts, "LibertinusSerif-Regular.otf"));
    public ResumeFont Bold { get; } = new(Path.Combine(fonts, "LibertinusSerif-Bold.otf"));

    public ResumeFont Font(Run run) => run.IsBold ? Bold : Regular;

    public double CapHeight(bool isBold) => isBold ? Bold.CapitalPart : Regular.CapitalPart;

    /// <summary>The width of runs next to each other.</summary>
    public double Width(IEnumerable<Run> runs, double size) => runs.Sum(run => size * Font(run).Shape(run.Text).Sum(glyph => glyph.Advance) / Font(run).UnitsPerEm);

    /// <summary>The runs, split into lines that aren't wider than this.</summary>
    public List<Run[]> Lines(IReadOnlyList<Run> runs, double size, double width)
    {
        var text = string.Concat(runs.Select(run => run.Text));
        var lines = new List<Run[]>();
        var start = 0;
        while (start < text.Length)
        {
            Run[] LineTo(int end) => Part(runs, start, end - (text[start..end].Length - text[start..end].TrimEnd().Length));
            bool Fits(int end) => Width(LineTo(end), size) <= width;
            var breaks = Enumerable.Range(start + 1, text.Length - start).Where(place => CanBreak(text, place));
            var end = breaks.TakeWhile(Fits).LastOrDefault();
            // A word that's too long for a line is split where the line is full.
            if (end == 0)
                end = Enumerable.Range(start + 1, text.Length - start).Where(place => place == text.Length || !char.IsLowSurrogate(text[place])).TakeWhile(Fits).LastOrDefault(start + 1);
            lines.Add(LineTo(end));
            start = end;
        }
        return lines;
    }

    /// <summary>Whether a line can end before this place: after a space, and after a hyphen or slash inside a word.</summary>
    private static bool CanBreak(string text, int place)
    {
        if (place == text.Length) return true;
        var (before, after) = (text[place - 1], text[place]);
        if (IsSpace(after)) return false;
        if (IsSpace(before)) return true;
        if (before is '–' or '—') return char.IsLetterOrDigit(after);
        return before is '-' or '/' && char.IsLetter(after) && place > 1 && char.IsLetterOrDigit(text[place - 2]);
    }

    /// <summary>The spaces between words. Others are there to keep words together.</summary>
    private static bool IsSpace(char letter) => char.IsWhiteSpace(letter) && letter is not ('\u00a0' or '\u202f' or '\u2007');

    private static Run[] Part(IReadOnlyList<Run> runs, int start, int end)
    {
        var parts = new List<Run>();
        var position = 0;
        foreach (var run in runs)
        {
            var (from, to) = (Math.Max(start - position, 0), Math.Min(end - position, run.Text.Length));
            if (from < to) parts.Add(run with { Text = run.Text[from..to] });
            position += run.Text.Length;
        }
        return [.. parts];
    }
}
