using System.Globalization;
using System.Text.RegularExpressions;

namespace CVScout.ResumeMaker;

/// <summary>
/// Checks that every line of a resume is backed by the experience document.
///
/// This catches what code can catch: a quote that isn't there, and numbers, names and claims of leading that the quote or entry doesn't
/// have. It can't tell whether a sentence is a fair summary, so the agent and the user still read the result.
/// </summary>
internal sealed class Checks
{
    private static readonly Regex skillRow = Pattern.Exact(@"^\| [^|]+ \| ([^|]+) \|$", byLine: true);
    private static readonly Regex between = Pattern.Exact(@",\s*|\s*[()]\s*|\s+and\s+");
    private static readonly Regex gpa = Pattern.Exact(@"GPA (\d\.\d+)");
    private static readonly Regex listItem = Pattern.Exact("^[-*] .+$", byLine: true);

    private readonly Experience document;
    private readonly string skills;
    private readonly string[] skillNames;

    public Checks(Experience document)
    {
        this.document = document;
        skills = Experience.Plain(document.Skills);
        skillNames = [.. skillRow.Matches(document.Skills).SelectMany(row => between.Split(Experience.Plain(row.Groups[1].Value)))
            .Where(name => name.Length > 3 && name != "Skills")];
    }

    /// <summary>The resume, and everything wrong with it.</summary>
    public (ResumePage Page, List<string> Problems) Check(Content content)
    {
        var problems = new List<string>();
        if (content.Summary is { } summary) problems.AddRange(Check(summary, "The summary", document.Text));
        var page = new ResumePage(document.Contact)
        {
            Summary = content.Summary?.Text.Trim() ?? "",
            Experience = Check(content.Experience, EntryKind.Job, problems),
            Projects = Check(content.Projects, EntryKind.Project, problems),
            Skills = content.Skills.Select(group => new ResumePage.SkillGroup(group.Name, string.Join(", ", group.Items))).ToItems(),
            Education = document.Education.Select(entry => Shown(entry) with { Gpa = gpa.Match(entry.Text).Groups[1].Value }).ToItems(),
        };
        foreach (var group in content.Skills)
        {
            var unknown = group.Items.Where(item => !Has(skills, Experience.Plain(item))).ToList();
            if (unknown.Count > 0) problems.Add($"Skills: {string.Join(", ", unknown)} isn't in the experience document's Skills table");
        }
        return (page, problems);
    }

    private static ResumePage.Entry Shown(Experience.Entry entry) => new(entry.Name, entry.Title, entry.Dates, entry.Link);

    private Items<ResumePage.Entry> Check(IEnumerable<Content.Entry> items, EntryKind kind, List<string> problems)
    {
        var found = new List<(Experience.Entry Entry, IReadOnlyList<Content.Line> Bullets)>();
        foreach (var item in items)
        {
            if (document.Find(kind, item.Name) is not { } entry)
            {
                var options = string.Join("; ", (kind == EntryKind.Job ? document.Jobs : document.Projects).Select(option => option.Name));
                problems.Add($"There is no {(kind == EntryKind.Job ? "job" : "project")} called \"{item.Name}\". There are: {options}");
            }
            else if (found.Any(other => other.Entry == entry))
            {
                problems.Add($"{entry.Name} is listed twice");
            }
            else
            {
                found.Add((entry, item.Bullets));
            }
        }
        foreach (var (entry, bullets) in found)
            foreach (var (i, bullet) in bullets.Index()) problems.AddRange(Check(bullet, $"{entry.Name}, bullet {i + 1}", $"{entry.Heading}\n{entry.Text}"));
        return found.Select(item => Shown(item.Entry) with { Bullets = item.Bullets.Select(bullet => bullet.Text.Trim()).ToItems() }).ToItems();
    }

    /// <summary>
    /// Whether the experience document has lines that aren't on this resume. Someone early in their career may have too few to fill a page.
    /// </summary>
    public bool HasMoreToTell(Content content)
    {
        var used = content.Experience.Concat(content.Projects).SelectMany(entry => entry.Bullets).SelectMany(line => line.Sources).Select(Experience.Plain).ToHashSet();
        return document.Jobs.Concat(document.Projects).SelectMany(entry => listItem.Matches(entry.Text)).Select(item => Experience.Plain(item.Value))
            .Any(line => !line.Contains("[CONFIRM") && !used.Any(quote => line.Contains(quote) || quote.Contains(line)));
    }

    // One line

    /// <summary>What is wrong with one line. <paramref name="scope"/> is the part of the document it may draw on.</summary>
    public IEnumerable<string> Check(Content.Line line, string place, string scope)
    {
        var text = Experience.Plain(line.Text);
        scope = Experience.Plain(scope);
        if (text == "") return [$"{place} is empty"];
        var quotes = line.Sources.Select(Experience.Plain).ToList();
        if (quotes.Count == 0) return [$"{place} has no source in the experience document"];
        var problems = new List<string>();
        foreach (var quote in quotes)
        {
            if (quote.Length < 15 || !scope.Contains(quote, StringComparison.OrdinalIgnoreCase))
                problems.Add($"{place}: the source \"{quote[..Math.Min(80, quote.Length)]}\" isn't in this part of the experience document, word for word");
            else if (quote.Contains("[CONFIRM"))
                problems.Add($"{place}: its source is waiting for the user to confirm it, so leave it off");
        }
        if (problems.Count > 0) return problems;
        var backing = string.Join(' ', quotes);
        problems.AddRange(Numbers(text).Except(Numbers(backing)).Order().Select(number => $"{place}: the number {number:#,0.######} isn't in its source"));
        var unknown = Names(text).Union(skillNames.Where(name => Has(text, name))).Where(name => !IsKnown(name, scope))
            .OrderBy(name => name.ToLowerInvariant(), StringComparer.Ordinal).ThenBy(name => name, StringComparer.Ordinal).ToList();
        if (unknown.Count > 0) problems.Add($"{place}: {string.Join(", ", unknown)} isn't mentioned in this part of the experience document");
        foreach (Match word in lowerWord.Matches(text.ToLowerInvariant()))
            if (claims.TryGetValue(word.Value, out var claim) && !claim.IsMatch(backing)) problems.Add($"{place}: its source doesn't say \"{word.Value}\"");
        return problems.Distinct();
    }

    private static readonly Regex lowerWord = Pattern.Exact("[a-z][a-z-]*");

    /// <summary>Words that make a claim bigger. They need the same claim in the source.</summary>
    private static readonly Dictionary<string, Regex> claims = new Dictionary<string, string>
    {
        ["led"] = @"\bled\b|\blead\b", ["lead"] = @"\bled\b|\blead\b", ["leading"] = @"\bled\b|\blead\b", ["sole"] = @"\bsole\b",
        ["solely"] = @"\bsole\b", ["single-handedly"] = @"\bsole\b", ["managed"] = @"\bmanag", ["mentored"] = @"\bmentor",
        ["spearheaded"] = @"\bled\b|\blead\b", ["headed"] = @"\bled\b|\blead\b", ["directed"] = @"\bdirect", ["expert"] = @"\bexpert",
        ["award-winning"] = @"\baward", ["first"] = @"\bfirst\b", ["best"] = @"\bbest\b", ["largest"] = @"\blargest\b", ["most"] = @"\bmost\b",
        ["only"] = @"\bonly\b", ["all"] = @"\ball\b", ["every"] = @"\bevery\b", ["senior"] = @"\bsenior\b", ["principal"] = @"\bprincipal\b",
    }.ToDictionary(claim => claim.Key, claim => Pattern.Loose(claim.Value));

    private static readonly string[] numberWords = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"];
    private static readonly Regex numberWord = Pattern.Loose($@"\b({string.Join('|', numberWords)})\b");
    private static readonly Regex number = Pattern.Loose(@"(?<![\w.])([0-9][0-9,]*(?:\.[0-9]+)?)\s?(k|m|b|thousand|million|billion)?\b");

    /// <summary>Names with a digit in them, such as GPT-4o, K3s and YOLOv8n.</summary>
    private static readonly Regex nameWithDigit = Pattern.Exact(@"\b[A-Za-z][A-Za-z.+#-]*\d(?:[\w.-]*\w)?");

    /// <summary>Capitals inside a word, or a capital at its start.</summary>
    private static readonly Regex name = Pattern.Exact(@"(?<![\w.])(?:[A-Z][\w+#]*|[a-z]+[A-Z][\w+#]*|\.NET)(?:[.-][A-Za-z][\w+#]*)*");
    private static readonly Regex sentenceEnd = Pattern.Exact(@"[.:;!?]\s+$");
    private static readonly Regex versioned = Pattern.Exact(@"-\d");

    /// <summary>Two names for one thing.</summary>
    private static readonly Dictionary<string, string> aliases = new() { ["kubernetes"] = "k3s", ["k8s"] = "k3s", ["postgres"] = "postgresql" };

    private static HashSet<decimal> Numbers(string text)
    {
        text = numberWord.Replace(nameWithDigit.Replace(text, " "), word => $"{Array.IndexOf(numberWords, word.Value.ToLowerInvariant()) + 1}");
        var numbers = new HashSet<decimal>();
        foreach (Match match in number.Matches(text))
        {
            var scale = match.Groups[2].Value.ToLowerInvariant() switch { "k" or "thousand" => 1e3m, "m" or "million" => 1e6m, "b" or "billion" => 1e9m, _ => 1 };
            // Up to a thousand trillions, which no resume needs.
            if (decimal.TryParse(match.Groups[1].Value.Replace(",", ""), CultureInfo.InvariantCulture, out var value) && value < 1e15m)
                numbers.Add(Math.Round(value * scale, 6));
        }
        return numbers;
    }

    private static bool Has(string text, string name) => Pattern.Loose($@"(?<![\w+#]){Regex.Escape(name)}(?![\w+#])").IsMatch(text);

    /// <summary>Words that look like the name of a product, technology or organization.</summary>
    private static HashSet<string> Names(string text)
    {
        var found = nameWithDigit.Matches(text).Select(match => match.Value).ToHashSet();
        foreach (Match word in name.Matches(text))
        {
            var startsSentence = word.Index == 0 || sentenceEnd.IsMatch(text[..word.Index]);
            var rest = word.Value[1..];
            // "Built" at the start of a sentence isn't a name, but "FastAPI" and "AWS" are.
            var isOrdinary = rest.Any(char.IsLower) && !rest.Any(char.IsUpper);
            if (!(startsSentence && isOrdinary)) found.Add(word.Value);
        }
        return found;
    }

    private static bool IsKnown(string name, string text)
    {
        if (Has(text, name) || Has(text, aliases.GetValueOrDefault(name.ToLowerInvariant(), name))) return true;
        // LLMs for LLM, and Python-based for Python.
        if ((name.EndsWith('s') && Has(text, name[..^1])) || Has(text, $"{name}s")) return true;
        // GPT-5 isn't covered by another GPT.
        if (versioned.IsMatch(name)) return false;
        var parts = name.Split('-', '/').Where(part => part != "" && char.IsUpper(part[0])).ToList();
        return parts.Count > 0 && !(parts is [var only] && only == name) && parts.All(part => IsKnown(part, text));
    }
}
