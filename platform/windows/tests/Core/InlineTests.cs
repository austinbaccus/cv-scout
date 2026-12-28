namespace CVScout.Tests.Core;

public sealed class InlineTests
{
    [Fact]
    public void BoldWordsLinksAndCodeAreFound()
    {
        Assert.Equal(
            [new("I "), new("lead", IsBold: true), new(" a "), new("small", IsItalic: true), new(" team at "), new("Acme", Link: "https://acme.com/a_(b)"), new(", with "), new("a*b*c"), new(".")],
            InlineText.Of("I **lead** a *small* team at [Acme](https://acme.com/a_(b)), with `a*b*c`."));
        Assert.Equal([new("See ", IsBold: true), new("this", IsBold: true, Link: "https://a.com")], InlineText.Of("**See [this](https://a.com)**"));
        Assert.Equal([new("https://a.com", Link: "https://a.com")], InlineText.Of("<https://a.com>"));
    }

    [Theory]
    [InlineData("2 * 3 * 4 and snake_case_name")]
    [InlineData("[ ] to do, C# and C++ < 5 `")]
    [InlineData("")]
    public void OtherSignsStay(string text) => Assert.Equal(text, string.Concat(InlineText.Of(text).Select(part => part.Text)));

    [Fact]
    public void ABackslashTakesTheMeaningAway() => Assert.Equal([new("*not* a [link](x)")], InlineText.Of(@"\*not\* a \[link](x)"));
}
