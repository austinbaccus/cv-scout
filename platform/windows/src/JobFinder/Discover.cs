using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;

namespace CVScout.JobFinder;

/// <summary>
/// Finds the boards of companies nobody added: from a list that comes with the app, and once a month from the web. Common Crawl publishes an
/// index of the pages it has visited, sorted by address. The part about one hiring system is small, and the addresses in it name the
/// companies.
/// </summary>
internal sealed class Discover
{
    private const string Collections = "https://data.commoncrawl.org/cc-index/collections/";
    private static readonly Regex collection = Pattern.Exact(@"CC-MAIN-[0-9]{4}-[0-9]{2}");

    /// <summary>Where each system's addresses are in the index, and which part of one names the board.</summary>
    private static readonly (string Feed, string Prefix, Regex Address)[] places =
    [
        Place("greenhouse", "io,greenhouse,boards)", @"boards\.greenhouse\.io/([\w-]+)"),
        Place("greenhouse", "io,greenhouse,job-boards)", @"job-boards\.greenhouse\.io/([\w-]+)"),
        Place("ashby", "com,ashbyhq,jobs)", @"jobs\.ashbyhq\.com/([\w.%-]+)"),
        Place("lever", "co,lever,jobs)", @"jobs\.lever\.co/([\w.%-]+)"),
        Place("smartrecruiters", "com,smartrecruiters,", @"(?:jobs|careers)\.smartrecruiters\.com/([\w-]+)"),
        Place("workday", "com,myworkdayjobs,", @"([\w-]+\.wd[0-9]+)\.myworkdayjobs\.com/(?:[a-z]{2}-[a-z]{2}(?=/)/)?([\w-]+)"),
    ];

    private static (string, string, Regex) Place(string feed, string prefix, string address) =>
        (feed, prefix, Pattern.Loose($@"""url"": ""https?://{address}"));

    private static readonly Regex notABoard =
        Pattern.Loose(@"^(embed|v1|robots|favicon|sitemap|wday|_next|api|static|assets|oneclick-ui|sr-jobs|[a-z]{2}|[a-z]{2}-[a-z]{2})$");
    private static readonly Regex notForMost =
        Pattern.Loose("private|referral|confidential|internal|redeploy|agency|campus|early|student|intern|universit|co-?op|emea|apac");
    private const int SitesPerCompany = 2;

    // The list that comes with the app

    /// <summary>Reads a table with the columns feed, board, name and industry.</summary>
    public static IEnumerable<FoundBoard> BoardsInTable(string text) =>
        from line in text.Split('\n').Skip(1)
        let cells = Cells(line.TrimEnd('\r'))
        where cells.Count >= 2 && cells[0] != "" && cells[1] != ""
        select new FoundBoard(cells[0], cells[1], cells.ElementAtOrDefault(2)?.OrNull(), cells.ElementAtOrDefault(3)?.OrNull());

    /// <summary>The cells of one row. A cell with a comma in it is in quotes, and a quote in it is written twice.</summary>
    private static List<string> Cells(string line)
    {
        var cells = new List<string>();
        var cell = new StringBuilder();
        var isQuoted = false;
        foreach (var letter in line)
        {
            if (letter == '"')
            {
                isQuoted = !isQuoted;
                // This one follows the end of a quote, so the two together mean one quote.
                if (isQuoted && cell.Length > 0) cell.Append('"');
            }
            else if (letter == ',' && !isQuoted)
            {
                cells.Add(cell.ToString());
                cell.Clear();
            }
            else
            {
                cell.Append(letter);
            }
        }
        cells.Add(cell.ToString());
        return cells;
    }

    // The web

    private readonly Web web;
    private readonly string folder;
    private readonly long size;

    /// <summary>How much of the list of blocks is read at a time.</summary>
    private readonly int step;
    private readonly CancellationToken stop;

    private Discover(Web web, string folder, long size, int step, CancellationToken stop) =>
        (this.web, this.folder, this.size, this.step, this.stop) = (web, folder, size, step, stop);

    /// <summary>Every board in the newest index.</summary>
    public static async Task<List<FoundBoard>> SearchTheWeb(Web web, CancellationToken stop, int step = 400_000)
    {
        var list = await web.Ask($"{Collections}index.html", 60, stop).ConfigureAwait(false);
        if (list.IsError) throw new SiteProblem($"Common Crawl answered with error {list.Status}");
        var newest = collection.Matches(Encoding.UTF8.GetString(list.Body)).Select(match => match.Value).Max(StringComparer.Ordinal)
            ?? throw new SiteProblem("Common Crawl has no index");
        var folder = $"{Collections}{newest}/indexes/";
        var head = await web.Ask($"{folder}cluster.idx", 30, stop, HttpMethod.Head).ConfigureAwait(false);
        if (head.IsError || head.Length is not { } size) throw new SiteProblem("Common Crawl's index can't be read");
        var index = new Discover(web, folder, size, step, stop);
        var found = new List<FoundBoard>();
        foreach (var (feed, prefix, address) in places)
            found.AddRange((await index.BoardsUnder(prefix, address).ConfigureAwait(false)).Select(board => new FoundBoard(feed, board)));
        return found;
    }

    private async Task<IEnumerable<string>> BoardsUnder(string prefix, Regex address)
    {
        // How often each board was seen, in the order of the first time. Workday's have a host too.
        var seen = new OrderedDictionary<(string Host, string Name), int>();
        foreach (var block in await Blocks(prefix).ConfigureAwait(false))
        {
            if (block.Split('\t') is not [_, var file, var first, var length, ..] || !long.TryParse(first, CultureInfo.InvariantCulture, out var offset)
                || !int.TryParse(length, CultureInfo.InvariantCulture, out var count))
                throw new SiteProblem("Common Crawl's index has changed");
            var lines = Encoding.UTF8.GetString(Unpacked(await Part(file, offset, count).ConfigureAwait(false))).Split('\n');
            foreach (var line in lines.Where(line => line.StartsWith(prefix, StringComparison.Ordinal)))
            {
                if (address.Match(line) is not { Success: true } match) continue;
                var names = match.Groups.Values.Skip(1).Select(group => Uri.UnescapeDataString(group.Value)).ToList();
                var board = names.Count == 2 ? (names[0], names[1]) : ("", names[0]);
                seen[board] = seen.GetValueOrDefault(board) + 1;
            }
        }
        var boards = seen.Where(board => !notABoard.IsMatch(board.Key.Name));
        return prefix.Contains("workday") ? WorkdaySites(boards.Select(board => (board.Key.Host, board.Key.Name, board.Value))) : boards.Select(board => board.Key.Name);
    }

    /// <summary>The busiest public sites of each company. The same site can appear in several spellings, and the most common one is kept.</summary>
    private static IEnumerable<string> WorkdaySites(IEnumerable<(string Host, string Name, int Count)> seen) =>
        from site in seen.Where(site => !notForMost.IsMatch(site.Name)).OrderByDescending(site => site.Count)
        group site by site.Host.ToLowerInvariant() into company
        from name in company.GroupBy(site => site.Name.ToLowerInvariant()).OrderByDescending(spellings => spellings.Sum(site => site.Count)).Take(SitesPerCompany)
        select $"{company.Key}/{name.First().Name}";

    private async Task<byte[]> Part(string file, long start, long length)
    {
        for (var attempt = 1; attempt <= 3; attempt++)
        {
            try
            {
                var answer = await web.Ask($"{folder}{file}", 60, stop, headers: ("Range", $"bytes={start}-{start + length - 1}")).ConfigureAwait(false);
                if (answer.Status == 206) return answer.Body;
                if (!answer.IsError) throw new SiteProblem("Common Crawl sent a whole file instead of a part");
            }
            catch (SiteProblem) when (attempt < 3) { }
        }
        throw new SiteProblem("Common Crawl's index can't be read");
    }

    /// <summary>One character for each byte, so that comparing texts compares bytes.</summary>
    private async Task<string> PartOfList(long start, long length) =>
        Encoding.Latin1.GetString(await Part("cluster.idx", start, Math.Min(length, size - start)).ConfigureAwait(false));

    /// <summary>
    /// The index is split into blocks of 3,000 addresses. cluster.idx holds the first address of each block, in order. This gives its lines
    /// for the blocks that can have an address with this prefix.
    /// </summary>
    private async Task<List<string>> Blocks(string prefix)
    {
        var position = await StartOf(prefix).ConfigureAwait(false);
        var isMidway = position > 0;
        string? before = null;
        var found = new List<string>();
        while (position < size)
        {
            var part = await PartOfList(position, step).ConfigureAwait(false);
            var end = part.LastIndexOf('\n');
            if (end < 0) break;
            position += end + 1;
            // The first line is probably cut off.
            foreach (var line in part[..end].Split('\n').Skip(isMidway ? 1 : 0))
            {
                if (line.StartsWith(prefix, StringComparison.Ordinal))
                {
                    // The first addresses can be at the end of the block before.
                    if (before is not null) found.Add(before);
                    before = null;
                    found.Add(line);
                }
                else if (string.CompareOrdinal(line, prefix) < 0)
                {
                    before = line;
                }
                else
                {
                    if (before is not null) found.Add(before);
                    return found;
                }
            }
            isMidway = false;
        }
        return found;
    }

    /// <summary>Somewhere shortly before the first block with this prefix.</summary>
    private async Task<long> StartOf(string prefix)
    {
        var (low, high) = (0L, size);
        while (high - low > 50_000)
        {
            var middle = (low + high) / 2;
            var lines = (await PartOfList(middle, 4_001).ConfigureAwait(false)).Split('\n');
            if (lines.Length > 2 && string.CompareOrdinal(lines[1], prefix) < 0) low = middle; else high = middle;
        }
        return low;
    }

    /// <summary>The content of a gzip file.</summary>
    public static byte[] Unpacked(byte[] file)
    {
        try
        {
            using var unpacked = new MemoryStream();
            using (var packed = new GZipStream(new MemoryStream(file), CompressionMode.Decompress)) packed.CopyTo(unpacked);
            return unpacked.ToArray();
        }
        catch (InvalidDataException)
        {
            throw new SiteProblem("Common Crawl sent something unexpected");
        }
    }
}
