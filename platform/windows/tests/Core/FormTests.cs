namespace CVScout.Tests.Core;

public sealed class FormTests : IDisposable
{
    private readonly Installation app = new();

    public void Dispose() => app.Dispose();

    [Fact]
    public void TheProfileSurvivesTheForm()
    {
        var saved = app.Store.Profile();
        var form = new ProfileForm(saved);
        Assert.Equal(saved, form.Profile());
        Assert.Equal(form, new ProfileForm(saved));
        form = form with { PayMin = "$90,000", PayMax = "200000", JobTitles = "Dental Hygienist\r\n\r\n  Dental Assistant \n", NewPlace = " Reno, NV " };
        form = form.AddPlace() with { NewPlace = "reno, nv" };
        form = form.AddPlace() with { NewPlace = "Boise, ID" };
        var changed = app.Store.ChangeProfile(_ => form.Profile());
        Assert.Equal(90_000, changed.PayMin);
        Assert.Equal(["Dental Hygienist", "Dental Assistant"], changed.JobTitles);
        Assert.Equal(["Reno, NV", "Boise, ID"], changed.PreferredPlaces);
        Assert.Equal(["Boise, ID"], form.RemovePlace("Reno, NV").Profile().PreferredPlaces);
        Assert.Equal([Workplace.Remote, Workplace.Onsite], form.With(Workplace.Hybrid, false).Workplaces);
    }

    [Fact]
    public void ANumberThatIsMissingIsRefused() => Expect.Refused(
        "The most years has to be a whole number", () => (new ProfileForm(app.Store.Profile()) with { YearsMax = "" }).Profile());

    [Fact]
    public void DocumentsAreTakenApart()
    {
        const string text = """
            # Sam **Doe**

            <!-- For agents:
            hidden -->
            First line
            goes on.

            ## Contact

            | Field | Value |
            |---|:--|
            | Email | a\|b |
            | Phone |
            After it

            - One
              goes on
              - Deeper
            - Two

            1. First
            10) Tenth
            ---
            > Said
            > twice
            ```sh
            # not a heading
            ```
            """;
        Assert.Equal<MarkdownBlock>(
        [
            new MarkdownBlock.Heading(1, "Sam **Doe**"), new MarkdownBlock.Paragraph("First line goes on."), new MarkdownBlock.Heading(2, "Contact"),
            new MarkdownBlock.Table(["Field", "Value"], [["Email", "a|b"], ["Phone", ""]]), new MarkdownBlock.Paragraph("After it"),
            new MarkdownBlock.Item("•", 0, "One goes on"), new MarkdownBlock.Item("•", 1, "Deeper"), new MarkdownBlock.Item("•", 0, "Two"),
            new MarkdownBlock.Item("1.", 0, "First"), new MarkdownBlock.Item("10)", 0, "Tenth"), new MarkdownBlock.Line(),
            new MarkdownBlock.Quote("Said twice"), new MarkdownBlock.Code("# not a heading"),
        ], MarkdownBlock.Blocks(text));
        Assert.Equal<MarkdownBlock>([new MarkdownBlock.Code("never closed")], MarkdownBlock.Blocks("```\nnever closed"));
        Assert.Empty(MarkdownBlock.Blocks(""));
        Assert.Equal<MarkdownBlock>([new MarkdownBlock.Paragraph("|")], MarkdownBlock.Blocks("|"));
        Assert.Equal<MarkdownBlock>([new MarkdownBlock.Paragraph("a | b")], MarkdownBlock.Blocks("a | b"));
    }
}
