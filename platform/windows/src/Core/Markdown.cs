using System.Text.RegularExpressions;

namespace CVScout.Core;

/// <summary>
/// The parts of a document that agents wrote in Markdown, to show below each other. The text in them can still have bold words, links and
/// code.
/// </summary>
public abstract record MarkdownBlock
{
    private MarkdownBlock() { }

    public sealed record Heading(int Level, string Text) : MarkdownBlock;
    public sealed record Paragraph(string Text) : MarkdownBlock;

    /// <summary>The marker is "•", or a number such as "2.".</summary>
    public sealed record Item(string Marker, int Depth, string Text) : MarkdownBlock;
    public sealed record Quote(string Text) : MarkdownBlock;
    public sealed record Table(Items<string> Header, Items<Items<string>> Rows) : MarkdownBlock;
    public sealed record Code(string Text) : MarkdownBlock;
    public sealed record Line : MarkdownBlock;

    private static readonly Regex heading = Pattern.Exact(@"^ {0,3}(#{1,6})\s+(.*?)\s*#*\s*$");
    private static readonly Regex item = Pattern.Exact(@"^(\s*)([-*+]|[0-9]{1,9}[.)])\s+(.*)$");
    private static readonly Regex ruler = Pattern.Exact(@"^ {0,3}([-*_])(\s*\1){2,}\s*$");
    private static readonly Regex underHeader = Pattern.Exact(@"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$");

    /// <summary>Notes for agents, which aren't part of the text.</summary>
    private static readonly Regex comment = Pattern.Exact(@"<!--[\s\S]*?-->");

    public static Items<MarkdownBlock> Blocks(string text)
    {
        var lines = comment.Replace(text, "").Replace("\r\n", "\n").Split('\n');
        var blocks = new List<MarkdownBlock>();
        // Lines that follow each other are one paragraph, or belong to the same item.
        var goesOn = false;
        // How far each level of the current list is indented.
        var indents = new List<int>();
        void Add(MarkdownBlock block, bool endsList = true)
        {
            blocks.Add(block);
            goesOn = !endsList;
            if (endsList) indents.Clear();
        }
        for (var i = 0; i < lines.Length;)
        {
            var line = lines[i++];
            var trimmed = line.Trim();
            if (trimmed == "")
            {
                goesOn = false;
            }
            else if (trimmed.StartsWith("```", StringComparison.Ordinal))
            {
                var code = lines.Skip(i).TakeWhile(line => !line.Trim().StartsWith("```", StringComparison.Ordinal)).ToList();
                Add(new Code(string.Join('\n', code)));
                i += code.Count + 1;
            }
            else if (heading.Match(line) is { Success: true } title)
            {
                Add(new Heading(title.Groups[1].Length, title.Groups[2].Value));
            }
            else if (ruler.IsMatch(line))
            {
                Add(new Line());
            }
            else if (item.Match(line) is { Success: true } found)
            {
                var indent = found.Groups[1].Value.Sum(space => space == '\t' ? 4 : 1);
                indents.RemoveAll(other => other >= indent);
                indents.Add(indent);
                var marker = found.Groups[2].Value;
                Add(new Item(char.IsAsciiDigit(marker[0]) ? marker : "•", indents.Count - 1, found.Groups[3].Value), endsList: false);
            }
            else if (line.Contains('|') && i < lines.Length && lines[i].Contains('-') && underHeader.IsMatch(lines[i])
                && Cells(lines[i]).Count == Cells(line).Count)
            {
                var header = Cells(line);
                var rows = lines.Skip(i + 1).TakeWhile(row => row.Contains('|')).Select(Cells)
                    .Select(cells => header.Select((_, column) => cells.ElementAtOrDefault(column) ?? "").ToItems()).ToItems();
                Add(new Table(header, rows));
                i += rows.Count + 1;
            }
            else if (trimmed.StartsWith('>'))
            {
                var quote = trimmed[1..].Trim();
                if (goesOn && blocks is [.., Quote before]) blocks[^1] = new Quote($"{before.Text} {quote}");
                else blocks.Add(new Quote(quote));
                goesOn = true;
            }
            else
            {
                if (goesOn && blocks is [.., Paragraph before]) blocks[^1] = new Paragraph($"{before.Text} {trimmed}");
                else if (goesOn && blocks is [.., Item start]) blocks[^1] = start with { Text = $"{start.Text} {trimmed}" };
                else
                {
                    blocks.Add(new Paragraph(trimmed));
                    if (line[0] != ' ') indents.Clear();
                }
                goesOn = true;
            }
        }
        return blocks.ToItems();
    }

    /// <summary>The cells of a row such as "| a | b |". A "\|" is part of a cell.</summary>
    private static Items<string> Cells(string row)
    {
        row = row.Trim().Replace(@"\|", "\0");
        if (row.StartsWith('|')) row = row[1..];
        if (row.EndsWith('|')) row = row[..^1];
        return row.Split('|').Select(cell => cell.Replace('\0', '|').Trim()).ToItems();
    }
}
