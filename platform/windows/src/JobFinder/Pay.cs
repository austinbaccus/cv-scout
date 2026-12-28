using System.Globalization;
using System.Text.RegularExpressions;

namespace CVScout.JobFinder;

/// <summary>Yearly pay in dollars.</summary>
internal sealed record Pay(int Low, int High)
{
    private static readonly Regex range = Pattern.Exact(
        @"\$\s?([0-9]{2,3}(?:,[0-9]{3})|[0-9]{2,3}(?:\.[0-9]+)?\s?[kK])(?:\.00)?(?:\s*USD)?\s*(?:-|–|—|to|and)\s*(?:USD\s*)?"
            + @"\$?\s?([0-9]{2,3}(?:,[0-9]{3})|[0-9]{2,3}(?:\.[0-9]+)?\s?[kK])\b");

    /// <summary>CA$, A$ and others.</summary>
    private static readonly Regex otherDollars = Pattern.Exact("(CA|C|A|AU|NZ|S|HK)$");

    /// <summary>null if one of the ends isn't stated.</summary>
    public static Pay? Of(long? low, long? high) => low is { } from && high is { } to ? new(Whole(from), Whole(to)) : null;

    private static int Whole(long amount) => (int)Math.Clamp(amount, 0, int.MaxValue);

    /// <summary>From the lowest to the highest of several ranges. null if none of them makes sense.</summary>
    public static Pay? Spanning(IEnumerable<Pay?> ranges)
    {
        var good = ranges.OfType<Pay>().Where(pay => pay.Low > 0 && pay.Low <= pay.High).ToList();
        return good.Count == 0 ? null : new(good.Min(pay => pay.Low), good.Max(pay => pay.High));
    }

    /// <summary>A range written in a text, such as "$150,000 - $190,000".</summary>
    public static Pay? In(string text) => Spanning(range.Matches(text).Select(match =>
    {
        if (otherDollars.IsMatch(text[Math.Max(0, match.Index - 4)..match.Index])) return null;
        var pay = new Pay(Amount(match.Groups[1].Value), Amount(match.Groups[2].Value));
        return pay is { Low: >= 40_000, High: <= 1_000_000 } ? pay : null;
    }));

    private static int Amount(string text)
    {
        var number = text.Replace(",", "").TrimEnd('k', 'K').Trim();
        return (int)(double.Parse(number, CultureInfo.InvariantCulture) * (text[^1] is 'k' or 'K' ? 1000 : 1));
    }
}

internal static class Workplaces
{
    private static readonly Regex onsite = Pattern.Loose(@"on-?\s?site|in-?\s?office");

    /// <summary>What a text says about where the work is done.</summary>
    public static Workplace? In(string? text)
    {
        bool Has(string word) => text?.Contains(word, StringComparison.OrdinalIgnoreCase) == true;
        if (Has("hybrid")) return Workplace.Hybrid;
        if (Has("remote") || Has("distributed")) return Workplace.Remote;
        return onsite.IsMatch(text ?? "") ? Workplace.Onsite : null;
    }
}
