namespace CVScout.Tests.Core;

public sealed class ScreeningTests : IDisposable
{
    private readonly Installation app = new();
    private Store Store => app.Store;

    public void Dispose() => app.Dispose();

    [Fact]
    public async Task OnlyAResumeThatPassedGetsAnApplication()
    {
        var job = app.Accepted();
        app.MakeResume(job, null);
        Assert.Equal([job], app.Needing(AgentStep.Screen));
        Assert.Empty(app.Needing(AgentStep.Prepare));
        await Expect.Refused("screened first", () => app.Prepare(job));
        app.Screen(job, Verdict.Improve);
        Assert.Empty(app.Needing(AgentStep.Screen));
        Assert.Empty(app.Needing(AgentStep.Prepare));
        Assert.Equal([job], app.Needing(AgentStep.Resume));
        await Expect.Refused("didn't pass", () => app.Prepare(job));
        app.MakeResume(job);
        Assert.Equal([job], app.Needing(AgentStep.Prepare));
        Assert.Empty(app.Needing(AgentStep.Resume));
        await app.Prepare(job);
    }

    [Fact]
    public void TheWriterHearsWhyUntilAVersionPasses()
    {
        var job = app.Accepted();
        Screening? Heard() => Store.JobsNeeding(AgentStep.Resume).Items.FirstOrDefault()?.Screening;
        Assert.Null(Heard());
        app.MakeResume(job, Verdict.Improve);
        Assert.Equal(["Show Go"], Heard()?.Changes);
        // A version that fails its checks isn't screened, so what was wrong before still counts.
        Store.FailResume(Store.SaveResume(job, "{}").Id, ["Too long"]);
        Assert.Equal(JobProgress.ResumeProblem, app.Progress(job));
        Assert.Equal(["Because"], Heard()?.Reasons);
        app.MakeResume(job);
        Store.SendBackResume(job, "Shorter");
        Assert.Equal([job], app.Needing(AgentStep.Resume));
        Assert.Null(Heard());
    }

    [Fact]
    public void AnAgentStopsAfterTwoRewritesAndTheUserDecides()
    {
        var job = app.Accepted();
        for (var version = 0; version <= Store.Rewrites; version++)
        {
            Assert.Equal([job], app.Needing(AgentStep.Resume));
            app.MakeResume(job, Verdict.Improve);
        }
        Assert.Empty(app.Needing(AgentStep.Resume));
        Assert.Equal(JobProgress.DecideResume, app.Progress(job));
        var resume = Store.ResumeFor(job)!.Id;
        Expect.Refused("has changed", () => Store.OverruleScreening(job, resume - 1));
        Store.OverruleScreening(job, resume);
        Assert.Equal([job], app.Needing(AgentStep.Prepare));
        // An agent that was still at it doesn't replace what the user chose. The user can.
        Expect.Refused("as it is", () => Store.SaveResume(job, "{}"));
        Expect.Refused("has changed", () => Store.OverruleScreening(job, resume));
        Store.SendBackResume(job, "Mention Go");
        Assert.Equal([job], app.Needing(AgentStep.Resume));
        Store.SaveResume(job, "{}");
    }

    [Fact]
    public void AVerdictIsAboutTheVersionThatWasRead()
    {
        var job = app.Accepted();
        app.MakeResume(job, null);
        var old = Store.ResumeToScreen(job).Resume.Id;
        app.MakeResume(job, null);
        Expect.Refused("has changed", () => Store.SaveScreening(job, old, Verdict.Interview, ["Good"]));
        app.Screen(job, Verdict.Interview);
        Expect.Refused("no resume that waits", () => app.Screen(job, Verdict.Improve));
    }

    [Fact]
    public void AVerdictNeedsItsReasons()
    {
        var job = app.Accepted();
        app.MakeResume(job, null);
        var resume = Store.ResumeToScreen(job).Resume.Id;
        void Refused(string problem, Verdict verdict, string reason, params Requirement[] requirements) =>
            Expect.Refused(problem, () => Store.SaveScreening(job, resume, verdict, [reason], requirements: requirements));
        Refused("reasons", Verdict.Interview, " ");
        Refused("changes", Verdict.Improve, "Weak");
        Refused("is required", Verdict.Unqualified, "Weak", new Requirement("Go", Shown.No, Required: false));
        Refused("Quote", Verdict.Interview, "Good", new Requirement("Go", Shown.Yes));
        Assert.Equal([job], app.Needing(AgentStep.Screen));
    }

    [Fact]
    public async Task AnApplicationThatWasPreparedBeforeGoesOn()
    {
        var job = app.Accepted();
        app.MakeResume(job);
        await app.Prepare(job);
        Store.Database.Write(db => db.Run("DELETE FROM resume_screenings"));
        Assert.Equal(JobProgress.ToApprove, app.Progress(job));
        Assert.Empty(app.Needing(AgentStep.Screen));
        Store.DiscardDraft(job);
        Assert.Equal([job], app.Needing(AgentStep.Screen));
    }
}
