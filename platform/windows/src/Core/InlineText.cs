using System.Text.RegularExpressions;

namespace CVScout.Core;

/// <summary>A piece of a line of Markdown that looks the same from its start to its end.</summary>
public sealed record InlineText(string Text, bool IsBold = false, bool IsItalic = false, string? Link = null)
{
    private static readonly Regex mark = Pattern.Exact(
        """
        \\(?<escaped>[\\`*_{}\[\]()#+.!|<>~-])
        |(?<ticks>`+)(?<code>.+?)(?<!`)\k<ticks>(?!`)
        |\[(?<name>(?:[^\[\]]|\[[^\[\]]*\])*)\]\((?<address>[^()\s]*(?:\([^()\s]*\)[^()\s]*)*)(?:\s+"[^"]*")?\)
        |<(?<bare>https?://[^\s<>]+)>
        |(?<strong>\*\*|__)(?=\S)(?<bold>.+?)(?<=\S)\k<strong>
        |\*(?=[^\s*])(?<italic>.+?)(?<=[^\s*])\*
        |(?<!\w)_(?=[^\s_])(?<italic>.+?)(?<=[^\s_])_(?!\w)
        """.ReplaceLineEndings(""));

    /// <summary>The bold words, links and code in a line. What isn't one of those stays as it's written.</summary>
    public static Items<InlineText> Of(string text) => Parts(text, new("")).ToItems();

    private static IEnumerable<InlineText> Parts(string text, InlineText style)
    {
        var plain = "";
        var end = 0;
        foreach (Match found in mark.Matches(text))
        {
            plain += text[end..found.Index];
            end = found.Index + found.Length;
            var groups = found.Groups;
            if (groups["escaped"].Success)
            {
                plain += groups["escaped"].Value;
                continue;
            }
            if (plain != "") yield return style with { Text = plain };
            plain = "";
            if (groups["code"].Success) yield return style with { Text = groups["code"].Value.Trim() };
            if (groups["bare"].Success) yield return style with { Text = groups["bare"].Value, Link = groups["bare"].Value };
            var inside = groups["name"].Success ? Parts(groups["name"].Value, style with { Link = groups["address"].Value })
                : groups["bold"].Success ? Parts(groups["bold"].Value, style with { IsBold = true })
                : groups["italic"].Success ? Parts(groups["italic"].Value, style with { IsItalic = true }) : [];
            foreach (var part in inside) yield return part;
        }
        plain += text[end..];
        if (plain != "") yield return style with { Text = plain };
    }
}
