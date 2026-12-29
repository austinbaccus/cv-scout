namespace CVScout.ResumeMaker;

/// <summary>A piece of text in one style.</summary>
internal sealed record Run(string Text, bool IsBold = false, string? Link = null);

/// <summary>
/// Where everything goes on the page. Everything is in points, from the top left corner.
///
/// It's one column with standard headings, so that hiring software reads the text in the right order. The distances are the ones of the
/// portable version's template: a line reaches from the top of its capitals to its baseline, and the gaps come in between.
/// </summary>
internal sealed class Layout
{
    public sealed record Text(IReadOnlyList<Run> Runs, double Size, double X, double Baseline);

    public const double Width = 612;
    public const double Height = 792;
    public const double Side = 46.8;
    private const double Top = 39.6;
    private const double Bottom = Height - Top;

    /// <summary>The whole page should be used. What is left below this is spread over the gaps between the sections.</summary>
    public const int Full = 95;

    private const double Size = 10.5;
    private const double Small = 9.5;
    private const double Leading = 0.55;
    private const double HeadingSize = 11.5;
    private const double HeadingUnit = 12.6;

    private readonly Typesetter typesetter;
    private readonly List<Text> texts = [];
    private readonly List<double> rules = [];

    /// <summary>The baseline of the last line.</summary>
    private double end = Top;

    /// <summary>The gap that the last block asks for below it.</summary>
    private double below;

    /// <summary>The first of the texts and rules in each section that may move down.</summary>
    private readonly List<(int Text, int Rule)> sections = [];

    public IReadOnlyList<Text> Texts => texts;

    /// <summary>How far down each heading's line is.</summary>
    public IReadOnlyList<double> Rules => rules;

    /// <summary>How much of the page the text needs, in percent.</summary>
    public int Fill { get; }

    public Layout(ResumePage page, Typesetter typesetter)
    {
        this.typesetter = typesetter;
        AddHeader(page.Contact);
        if (page.Summary != "")
        {
            AddHeading("Summary");
            Add([new(page.Summary)], above: 0.6 * Size, below: 0.6 * Size);
        }
        StartSection("Experience");
        foreach (var entry in page.Experience) Add(entry);
        if (page.Projects.Count > 0)
        {
            StartSection("Projects");
            foreach (var entry in page.Projects) Add(entry);
        }
        StartSection("Skills");
        foreach (var group in page.Skills) Add([new($"{group.Group}:", IsBold: true), new($" {group.Items}")], above: Leading * Size, below: Leading * Size);
        if (page.Education.Count > 0)
        {
            StartSection("Education");
            foreach (var entry in page.Education)
            {
                Add(entry);
                if (entry.Gpa != "") Add([new($"GPA {entry.Gpa}")], above: 0, below: 0.6 * Size);
            }
        }
        Fill = (int)Math.Ceiling(100 * (end - Top) / (Bottom - Top));
        // Only when it's full, so that a page with too little on it still looks that way.
        if (Fill is >= Full and <= 100) Spread();
    }

    /// <summary>Shares what is left of an almost full page between the sections.</summary>
    private void Spread()
    {
        var share = (Bottom - end) / sections.Count;
        foreach (var (text, rule) in sections)
        {
            for (var i = text; i < texts.Count; i++) texts[i] = texts[i] with { Baseline = texts[i].Baseline + share };
            for (var i = rule; i < rules.Count; i++) rules[i] += share;
        }
    }

    // Blocks

    /// <summary>Moves down to the next baseline, for a line this high.</summary>
    private void Next(double capital, double above) => end += Math.Max(above, below) + capital;

    private double Capital(IReadOnlyList<Run> runs, double size) => size * runs.Max(run => typesetter.CapHeight(run.IsBold));

    private void Add(IReadOnlyList<Run> runs, double above, double below, double x = Side)
    {
        const double gap = Leading * Size;
        foreach (var (i, line) in typesetter.Lines(runs, Size, Width - Side - x).Index())
        {
            if (i > 0) this.below = gap;
            Next(Capital(line, Size), i == 0 ? above : gap);
            texts.Add(new(line, Size, x, end));
        }
        this.below = below;
    }

    private void AddCentered(IReadOnlyList<Run> runs, double size, double above)
    {
        Next(Capital(runs, size), above);
        texts.Add(new(runs, size, (Width - typesetter.Width(runs, size)) / 2, end));
        below = 0;
    }

    private void AddHeader(IReadOnlyDictionary<string, string> contact)
    {
        AddCentered([new(contact["Name"], IsBold: true)], 20, above: 0);
        var between = new Run("  |  ");
        AddCentered(
            [new(contact["Location"]), between, new(contact["Phone"]), between, new(contact["Email"], Link: $"mailto:{contact["Email"]}")],
            Small, above: 20 * 0.75 / 1.4);
        var links = new[] { "GitHub", "LinkedIn" }.Select(contact.GetValueOrDefault).OfType<string>().Select(link => new Run(Short(link), Link: link)).ToList();
        if (links.Count > 0) AddCentered([.. links.SelectMany((link, i) => i == 0 ? [link] : new[] { between, link })], Small, above: Leading * Small);
    }

    private void StartSection(string title)
    {
        sections.Add((texts.Count, rules.Count));
        AddHeading(title);
    }

    private void AddHeading(string title)
    {
        Run[] runs = [new(title, IsBold: true)];
        Next(Capital(runs, HeadingSize), HeadingUnit);
        texts.Add(new(runs, HeadingSize, Side, end));
        end += 3;
        rules.Add(end);
        below = 0.6 * HeadingUnit;
    }

    private void Add(ResumePage.Entry entry)
    {
        List<Run> runs = [new(entry.Name, IsBold: true)];
        if (entry.Title != "") runs.Add(new($", {entry.Title}"));
        if (entry.Link != "") runs.AddRange([new(" ("), new(Short(entry.Link), Link: entry.Link), new(")")]);
        Add(runs, above: 0.85 * Size, below: 0.5 * Size);
        if (entry.Dates != "")
        {
            Run[] dates = [new(entry.Dates)];
            var x = Width - Side - typesetter.Width(dates, Size);
            var last = texts[^1];
            if (last.X + typesetter.Width(last.Runs, Size) + Size > x)
            {
                below = Leading * Size;
                Next(Capital(dates, Size), above: 0);
            }
            else
            {
                // The capitals of the bold font are a little lower.
                end += Math.Max(0, Capital(dates, Size) - Capital(last.Runs, Size));
                texts[^1] = last with { Baseline = end };
                FillGap(last, x);
            }
            texts.Add(new(dates, Size, x, end));
            below = 0.5 * Size;
        }
        foreach (var (i, bullet) in entry.Bullets.Index())
        {
            Run[] mark = [new("•")];
            const double x = Side + 0.4 * Size;
            var place = texts.Count;
            Add([new(bullet)], above: i == 0 ? 0 : Leading * Size, below: Leading * Size, x + typesetter.Width(mark, Size) + 0.5 * Size);
            texts.Insert(place, new(mark, Size, x, texts[place].Baseline));
        }
        if (entry.Bullets.Count > 0) below = 0.6 * Size;
    }

    /// <summary>
    /// Spaces between a title and its dates. Software that reads a page by where things are would otherwise take the dates on the right for a
    /// column of their own, and give them after the bullets or the next job.
    /// </summary>
    private void FillGap(Text title, double until)
    {
        var start = title.X + typesetter.Width(title.Runs, title.Size);
        var count = (int)((until - start) / typesetter.Width([new(" ")], title.Size));
        if (count > 0) texts.Add(new([new(new string(' ', count))], title.Size, start, end));
    }

    public static string Short(string address)
    {
        foreach (var start in new[] { "https://", "http://", "www." })
            if (address.StartsWith(start, StringComparison.Ordinal)) address = address[start.Length..];
        return address.TrimEnd('/');
    }
}
