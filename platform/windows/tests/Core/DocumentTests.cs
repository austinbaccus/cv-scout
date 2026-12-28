using static CVScout.Tests.Installation;

namespace CVScout.Tests.Core;

public sealed class DocumentTests : IDisposable
{
    private readonly Installation app = new();
    private Store Store => app.Store;

    public void Dispose() => app.Dispose();

    [Fact]
    public void ChangingOnePassageAndGoingBack()
    {
        var first = Store.DocumentVersions(PersonalDocument.Experience)[0].Version;
        Store.EditDocument(PersonalDocument.Experience, "20 patients", "25 patients", "Corrected the number");
        Assert.Contains("25 patients", Store.Document(PersonalDocument.Experience));
        Assert.Equal(["Corrected the number", ""], Store.DocumentVersions(PersonalDocument.Experience).Select(version => version.Note));
        Assert.Contains("20 patients", Store.Document("experience", first));
        // The passage is gone now, and one that's there more than once is unclear.
        foreach (var (old, problem) in new[] { ("20 patients", "isn't in the document"), ("|", "times"), ("", "isn't in") })
            Expect.Refused(problem, () => Store.EditDocument(PersonalDocument.Experience, old, "x"));
    }

    [Fact]
    public void AnExperienceTheResumeMakerCannotReadIsRefused()
    {
        foreach (var (text, problem) in new[]
        {
            (Experience.Replace("## Skills", "## Talents"), "no \"## Skills\" section"), (Experience.Replace("| Phone |", "| Mobile |"), "Phone"), ("", "empty"),
            (new string('x', 200_001), "200,000"),
        })
            Expect.Refused(problem, () => Store.SaveDocument(PersonalDocument.Experience, text));
        Assert.Equal(Experience, Store.Document(PersonalDocument.Experience));
    }

    [Fact]
    public void ANewInstallationSaysWhatIsMissing()
    {
        using var app = new Installation(isSetUp: false);
        Assert.Equal(Enum.GetValues<PersonalDocument>(), app.Store.MissingDocuments());
        Assert.DoesNotContain("experience", app.Store.DocumentNames());
        Expect.Refused("set-up", () => app.Store.Document(PersonalDocument.Experience));
        var profile = app.Store.Profile();
        Assert.Empty(profile.PreferredPlaces.Concat(profile.Industries).Concat(profile.JobTitles));
        Assert.Equal(50_000, profile.PayMin);
    }

    [Fact]
    public void SharedDocumentsAndInstructions()
    {
        Assert.Contains("long shot", Store.Document("job-fit"));
        Expect.Refused("There are: ", () => Store.Document("../README"));
        Expect.Refused("versions", () => Store.Document("job-fit", 1));
        Assert.Empty(ExperienceLayout.Problems(Store.Document("experience-template")));
        Assert.Equal(["set-up", "find-jobs", "rate-jobs", "make-resumes", "screen-resumes", "prepare-applications", "submit-applications", "check-email"], Store.Instructions().Select(step => step.Name));
        foreach (var name in new[] { "/rate-jobs", "/cv-rate-jobs" }) Assert.Contains("list_jobs_needing", Store.Instructions(name).Text);
        Assert.All(Store.Instructions(), step => Assert.NotEmpty(step.Description));
    }

    [Fact]
    public void TheProfileIsTidiedAndChecked()
    {
        var saved = Store.ChangeProfile(profile => profile with
        {
            PayMin = 120_000, PreferredPlaces = [" Boise,  ID ", "", "boise, id", "Reno, NV"], JobTitles = [" Dental  Hygienist", ""],
        });
        Assert.Equal(120_000, saved.PayMin);
        Assert.Equal(["Boise, ID", "Reno, NV"], saved.PreferredPlaces);
        Assert.Equal(["Dental Hygienist"], saved.JobTitles);
        foreach (var change in new Func<Profile, Profile>[]
        {
            profile => profile with { PayMax = 1 }, profile => profile with { YearsMin = 11 }, profile => profile with { Workplaces = [] },
            profile => profile with { PreferredPlaces = [], AnywhereInUs = false }, profile => profile with { PayMin = -1 },
            profile => profile with { JobTitles = [new string('x', 101)] },
        })
            Assert.Throws<Problem>(() => Store.ChangeProfile(change));
        Assert.Equal(saved, Store.Profile());
    }
}
