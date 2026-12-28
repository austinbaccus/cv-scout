using System.Buffers.Binary;
using System.Globalization;
using System.IO.Compression;
using System.Text;

namespace CVScout.ResumeMaker;

/// <summary>
/// Writes a resume as a PDF with real text in it: every glyph says which letters it stands for, so that hiring software reads the same
/// words as people do. It has the one page, two fonts and links a resume needs, and nothing else.
/// </summary>
internal static class PdfFile
{
    public static byte[] Write(Layout layout, ResumePage page, Typesetter typesetter)
    {
        FontInUse[] fonts = [new("F1", typesetter.Regular), new("F2", typesetter.Bold)];
        var drawing = new StringBuilder("0.5 w\n");
        var links = new List<string>();
        // A PDF counts from the bottom.
        foreach (var rule in layout.Rules)
            drawing.Append(Pdf($"{Layout.Side} {Layout.Height - rule} m {Layout.Width - Layout.Side} {Layout.Height - rule} l S\n"));
        drawing.Append("BT\n");
        foreach (var text in layout.Texts)
        {
            var baseline = Layout.Height - text.Baseline;
            var x = text.X;
            foreach (var run in text.Runs)
            {
                var font = fonts[run.IsBold ? 1 : 0];
                drawing.Append(Pdf($"/{font.Name} {text.Size} Tf 1 0 0 1 {x} {baseline} Tm [{font.Show(run.Text)}] TJ\n"));
                var end = x + typesetter.Width([run], text.Size);
                if (run.Link is not null && Uri.TryCreate(run.Link, UriKind.Absolute, out var link))
                {
                    var box = Pdf($"{x} {baseline - 0.25 * text.Size} {end} {baseline + 0.75 * text.Size}");
                    links.Add($"<< /Type /Annot /Subtype /Link /Rect [{box}] /Border [0 0 0] /A << /S /URI /URI {Words(link.AbsoluteUri)} >> >>");
                }
                x = end;
            }
        }
        drawing.Append("ET\n");

        var file = new Writer();
        var catalog = file.Reserve();
        var pages = file.Reserve();
        var used = fonts.Where(font => font.IsUsed).Select(font => $"/{font.Name} {font.AddTo(file)} 0 R").ToList();
        var content = file.AddStream(Encoding.ASCII.GetBytes(drawing.ToString()));
        var annotations = links.Select(link => $"{file.Add(link)} 0 R").ToList();
        var only = file.Add(Pdf(
            $"<< /Type /Page /Parent {pages} 0 R /MediaBox [0 0 {Layout.Width} {Layout.Height}] /Contents {content} 0 R")
            + $" /Resources << /Font << {string.Join(' ', used)} >> >> /Annots [{string.Join(' ', annotations)}] >>");
        file.Set(pages, $"<< /Type /Pages /Kids [{only} 0 R] /Count 1 >>");
        file.Set(catalog, $"<< /Type /Catalog /Pages {pages} 0 R /ViewerPreferences << /DisplayDocTitle true >> >>");
        var name = page.Contact["Name"];
        var details = file.Add($"<< /Title {Words($"{name} Resume")} /Author {Words(name)} /Producer (CV Scout) >>");
        return file.Finish(catalog, details);
    }

    private static string Pdf(FormattableString text) =>
        string.Format(CultureInfo.InvariantCulture, text.Format, [.. text.GetArguments().Select(part => part is double number ? Math.Round(number, 3) : part)]);

    /// <summary>Text that isn't on the page, such as the title.</summary>
    private static string Words(string text) => text.All(char.IsAscii)
        ? $"({text.Replace(@"\", @"\\").Replace("(", @"\(").Replace(")", @"\)")})"
        : $"<FEFF{Convert.ToHexString(Encoding.BigEndianUnicode.GetBytes(text))}>";

    /// <summary>One of the fonts, with the glyphs that the page uses.</summary>
    private sealed class FontInUse(string name, ResumeFont font)
    {
        private readonly SortedDictionary<uint, string> glyphs = [];

        public string Name => name;
        public bool IsUsed => glyphs.Count > 0;

        /// <summary>The glyphs of a text. The numbers between them move the next one closer, in thousandths of the font's size.</summary>
        public string Show(string text)
        {
            var shown = new StringBuilder();
            var correction = 0.0;
            foreach (var glyph in font.Shape(text))
            {
                if (glyphs.GetValueOrDefault(glyph.Id) is null or "") glyphs[glyph.Id] = glyph.Text;
                correction -= glyph.Offset;
                if (correction != 0) shown.Append(Pdf($"{Thousandths(correction)} "));
                shown.Append($"<{glyph.Id:X4}>");
                correction = glyph.Offset + font.WidthOf(glyph.Id) - glyph.Advance;
            }
            return shown.ToString();
        }

        private double Thousandths(double units) => units * 1000 / font.UnitsPerEm;

        public int AddTo(Writer file)
        {
            // Only a part of the font is in the file, which six letters in front of its name say.
            var fullName = $"CVSCOU+{font.Name}";
            var outlines = file.AddStream(FontOutlines.Only(font.Outlines, glyphs.Keys), "/Subtype /CIDFontType0C");
            var isBold = font.Name.EndsWith("Bold", StringComparison.Ordinal);
            var descriptor = file.Add(Pdf(
                $"<< /Type /FontDescriptor /FontName /{fullName} /Flags 4 /FontBBox [-200 {Thousandths(font.Descender)} 1200 {Thousandths(font.Ascender)}] /ItalicAngle 0")
                + Pdf($" /Ascent {Thousandths(font.Ascender)} /Descent {Thousandths(font.Descender)} /CapHeight {Thousandths(font.CapHeight)}")
                + $" /StemV {(isBold ? 120 : 80)} /FontFile3 {outlines} 0 R >>");
            var widths = string.Join(' ', glyphs.Keys.Select(glyph => Pdf($"{glyph} [{Thousandths(font.WidthOf(glyph))}]")));
            var glyphFont = file.Add(
                $"<< /Type /Font /Subtype /CIDFontType0 /BaseFont /{fullName} /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >>"
                    + $" /FontDescriptor {descriptor} 0 R /W [{widths}] >>");
            var letters = file.AddStream(Encoding.ASCII.GetBytes(Letters()));
            return file.Add(
                $"<< /Type /Font /Subtype /Type0 /BaseFont /{fullName} /Encoding /Identity-H /DescendantFonts [{glyphFont} 0 R] /ToUnicode {letters} 0 R >>");
        }

        /// <summary>The table that says which letters each glyph stands for. A box for a missing letter stands for nothing.</summary>
        private string Letters()
        {
            var map = new StringBuilder(
                """
                /CIDInit /ProcSet findresource begin
                12 dict begin
                begincmap
                /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
                /CMapName /Adobe-Identity-UCS def
                /CMapType 2 def
                1 begincodespacerange
                <0000> <FFFF>
                endcodespacerange

                """);
            // At most 100 can be listed together.
            foreach (var part in glyphs.Where(glyph => glyph.Key != 0 && glyph.Value != "").Chunk(100))
            {
                map.Append($"{part.Length} beginbfchar\n");
                foreach (var (glyph, text) in part) map.Append($"<{glyph:X4}> <{Convert.ToHexString(Encoding.BigEndianUnicode.GetBytes(text))}>\n");
                map.Append("endbfchar\n");
            }
            return map.Append("endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n").ToString();
        }
    }

    /// <summary>Numbers the parts of a PDF and lists where each one starts.</summary>
    private sealed class Writer
    {
        private readonly List<byte[]> parts = [];

        public int Reserve()
        {
            parts.Add([]);
            return parts.Count;
        }

        public void Set(int number, string content) => parts[number - 1] = Encoding.Latin1.GetBytes(content);

        public int Add(string content)
        {
            var number = Reserve();
            Set(number, content);
            return number;
        }

        public int AddStream(byte[] data, string about = "")
        {
            using var part = new MemoryStream();
            using var packed = new MemoryStream();
            using (var packer = new ZLibStream(packed, CompressionLevel.SmallestSize, leaveOpen: true)) packer.Write(data);
            part.Write(Encoding.ASCII.GetBytes($"<< /Length {packed.Length} /Filter /FlateDecode {about} >>\nstream\n"));
            packed.WriteTo(part);
            part.Write("\nendstream"u8);
            parts.Add(part.ToArray());
            return parts.Count;
        }

        public byte[] Finish(int catalog, int details)
        {
            using var file = new MemoryStream();
            void Write(string text) => file.Write(Encoding.Latin1.GetBytes(text));
            // Letters above ASCII tell other software that this isn't a text file.
            Write("%PDF-1.7\n%âãÏÓ\n");
            var places = new List<long>();
            foreach (var (i, part) in parts.Index())
            {
                places.Add(file.Length);
                Write($"{i + 1} 0 obj\n");
                file.Write(part);
                Write("\nendobj\n");
            }
            var table = file.Length;
            Write($"xref\n0 {parts.Count + 1}\n0000000000 65535 f \n");
            foreach (var place in places) Write($"{place:D10} 00000 n \n");
            Write($"trailer\n<< /Size {parts.Count + 1} /Root {catalog} 0 R /Info {details} 0 R >>\nstartxref\n{table}\n%%EOF\n");
            return file.ToArray();
        }
    }
}

/// <summary>Leaves the shapes that a page doesn't use out of a font, which makes a resume ten times smaller.</summary>
internal static class FontOutlines
{
    private const byte EndOfShape = 14;

    /// <summary>
    /// A copy of a CFF table in which every other glyph is empty. Nothing moves, so the rest of the table stays right, and the empty parts
    /// take no space once they're packed.
    /// </summary>
    public static byte[] Only(byte[] table, IEnumerable<uint> glyphs)
    {
        var copy = table.ToArray();
        // Behind the header are lists: the font's name, its main settings, and more.
        var names = Parts(table, table[2]);
        var settings = Parts(table, names.End);
        var shapes = Parts(table, ShapesIn(table.AsSpan(settings.Parts[0])));
        var kept = glyphs.ToHashSet();
        foreach (var (i, shape) in shapes.Parts.Index())
            // The first one is the box for letters that a font doesn't have. It always has to be there.
            if (i != 0 && !kept.Contains((uint)i)) copy.AsSpan(shape).Fill(EndOfShape);
        return copy;
    }

    /// <summary>The parts of a list, and where it ends: a count, the size of an offset, the offsets, and the content.</summary>
    private static (List<Range> Parts, int End) Parts(byte[] table, int start)
    {
        var count = BinaryPrimitives.ReadUInt16BigEndian(table.AsSpan(start));
        if (count == 0) return ([], start + 2);
        var size = table[start + 2];
        var content = start + 3 + (count + 1) * size - 1;
        var offsets = Enumerable.Range(0, count + 1).Select(i => content + table.Skip(start + 3 + i * size).Take(size).Aggregate(0, (offset, part) => (offset << 8) | part)).ToList();
        return ([.. offsets.Zip(offsets.Skip(1), (from, to) => from..to)], offsets[^1]);
    }

    /// <summary>Where the list of shapes is. The settings are numbers, each group followed by what they're for.</summary>
    private static int ShapesIn(ReadOnlySpan<byte> settings)
    {
        const byte shapes = 17;
        var number = 0;
        for (var i = 0; i < settings.Length;)
        {
            var first = settings[i];
            switch (first)
            {
                case shapes: return number;
                case 12: i += 2; break;
                case < 22: i++; break;
                case 28: number = BinaryPrimitives.ReadInt16BigEndian(settings[(i + 1)..]); i += 3; break;
                case 29: number = BinaryPrimitives.ReadInt32BigEndian(settings[(i + 1)..]); i += 5; break;
                // A number with a point in it goes on until half a byte says that it ends.
                case 30:
                    do i++; while ((settings[i] & 0x0f) != 0x0f && settings[i] >> 4 != 0x0f);
                    i++;
                    break;
                case < 247: number = first - 139; i++; break;
                case < 251: number = (first - 247) * 256 + settings[i + 1] + 108; i += 2; break;
                default: number = -(first - 251) * 256 - settings[i + 1] - 108; i += 2; break;
            }
        }
        throw new InvalidDataException("The resume's font has no shapes");
    }
}
