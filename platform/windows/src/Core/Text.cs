using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace CVScout.Core;

public static class TextHelpers
{
    extension(string text)
    {
        /// <summary>null when there is nothing but space.</summary>
        public string? OrNull() => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

        /// <summary>Several spaces or line breaks become one space.</summary>
        public string SingleSpaced() => string.Join(' ', text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

        /// <summary>Without accents, so "San José" is "San Jose".</summary>
        public string Plain()
        {
            var plain = new StringBuilder(text.Length);
            foreach (var letter in text.Normalize(NormalizationForm.FormKD))
                if (CharUnicodeInfo.GetUnicodeCategory(letter) != UnicodeCategory.NonSpacingMark) plain.Append(letter);
            return plain.ToString();
        }

        /// <summary>Only the words, with one space between them.</summary>
        internal string Words(string alsoKept = "")
        {
            var words = new StringBuilder(text.Length);
            foreach (var rune in text.EnumerateRunes())
            {
                if (IsWord(rune) || (rune.IsAscii && alsoKept.Contains((char)rune.Value))) words.Append(rune);
                else if (words.Length > 0 && words[^1] != ' ') words.Append(' ');
            }
            return words.ToString().TrimEnd(' ');
        }

    }

    /// <summary>A letter, a digit or an underscore, in any language.</summary>
    internal static bool IsWord(Rune rune) =>
        rune.Value == '_' || Rune.GetUnicodeCategory(rune) is UnicodeCategory.UppercaseLetter or UnicodeCategory.LowercaseLetter
            or UnicodeCategory.TitlecaseLetter or UnicodeCategory.ModifierLetter or UnicodeCategory.OtherLetter
            or UnicodeCategory.DecimalDigitNumber or UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber;

    /// <summary>Such as "120,000", whatever the computer's language is, because it's part of an English sentence.</summary>
    public static string Grouped(this int number) => number.ToString("N0", CultureInfo.InvariantCulture);
}

internal static class Pattern
{
    /// <summary>Upper and lower case are the same. With <paramref name="byLine"/>, "^" and "$" are the ends of each line.</summary>
    public static Regex Loose(string pattern, bool byLine = false) => New(pattern, RegexOptions.IgnoreCase, byLine);

    public static Regex Exact(string pattern, bool byLine = false) => New(pattern, RegexOptions.None, byLine);

    private static Regex New(string pattern, RegexOptions options, bool byLine) =>
        new(pattern, options | RegexOptions.CultureInvariant | (byLine ? RegexOptions.Multiline : RegexOptions.None));
}
