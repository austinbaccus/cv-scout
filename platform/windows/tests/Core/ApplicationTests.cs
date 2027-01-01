using static CVScout.Tests.Installation;

namespace CVScout.Tests.Core;

public sealed class ApplicationTests : IDisposable
{
    private readonly Installation app = new();
    private Store Store => app.Store;

    public void Dispose() => app.Dispose();

    private Application Apply(int n = 1)
    {
        Store.SavePostings([Posting(n)]);
        return Store.AddApplication(app.Id(n));
    }

    [Fact]
    public void TheStageStaysAfterARejection()
    {
        var id = Apply().Id;
        Assert.Equal(Outcome.Interviewing, Store.ChangeApplication(id, stage: Stage.Round3).Outcome);
        Expect.Refused("no offer", () => Store.ChangeApplication(id, outcome: Outcome.NoInterview));
        var done = Store.ChangeApplication(id, outcome: Outcome.NoOffer);
        Assert.Equal((Stage.Round3, Outcome.NoOffer), (done.Stage, done.Outcome));
        Assert.Equal([Stage.Applied, Stage.Round3, Stage.Round3], done.Events.Select(step => step.Stage));
        Assert.Empty(Store.Applications());
        Assert.Single(Store.Applications(ApplicationList.Decided));
    }

    [Fact]
    public void UndoingReturnsTheJobToTheQueue()
    {
        var application = Apply();
        Expect.Refused("already an application", () => Store.AddApplication(application.JobId));
        Assert.Empty(app.Queue(JobList.Accepted));
        Store.RemoveApplication(application.Id);
        Assert.Equal([1], app.Queue(JobList.Accepted));
    }

    [Fact]
    public void Stats()
    {
        var (first, second) = (Apply(1), Apply(2));
        Apply(3);
        Store.ChangeApplication(first.Id, stage: Stage.Round2);
        Store.ChangeApplication(first.Id, outcome: Outcome.Offer);
        Store.ChangeApplication(second.Id, outcome: Outcome.NoInterview);
        var stats = Store.Stats(TimeZoneInfo.FindSystemTimeZoneById("America/Los_Angeles"));
        Assert.Equal((3, 3, 1, 1), (stats.Applications, stats.ApplicationsThisWeek, stats.Interviews, stats.Outcomes[Outcome.Offer]));
        Assert.Equal([3, 1, 1, 1, 0, 0, 0, 0], stats.Reached.Select(reached => reached.Count));
        Assert.Equal([new DayCount(stats.Today, 3)], stats.PerDay);
    }

    [Fact]
    public void AJobSaysWhichResumeWasSent()
    {
        var job = app.Accepted();
        app.MakeResume(job);
        Assert.Null(Store.Job(job).SentResume);
        var application = Store.AddApplication(job);
        var file = Store.ResumeFor(job)!.File;
        Assert.NotNull(file);
        Assert.Equal([file], Store.Jobs(new(JobList.All) { Stage = JobStage.Applied }).Items.Select(applied => applied.SentResume));
        // It stays when there is an answer.
        foreach (var outcome in new[] { Outcome.NoInterview, Outcome.Withdrawn, Outcome.Offer })
        {
            Store.ChangeApplication(application.Id, outcome: outcome);
            Assert.Equal(file, Store.Job(job).SentResume);
        }
        Assert.Null(Store.Job(Apply(2).JobId).SentResume);
    }

    [Fact]
    public void ResumesStayInsideTheirFolder()
    {
        Directory.CreateDirectory(Path.Combine(Store.Folders.Resumes, "old"));
        File.WriteAllBytes(Path.Combine(Store.Folders.Resumes, "old", "acme.pdf"), Pdf);
        Assert.Equal(["old/acme.pdf"], Store.ResumeFiles().Select(file => file.Name));
        Assert.Equal(Pdf, File.ReadAllBytes(Store.ResumeFile("old/acme.pdf")));
        var outside = Path.Combine(app.Folder, "data.sqlite");
        foreach (var name in new[] { "../data.sqlite", @"..\data.sqlite", "old/../../data.sqlite", outside, "C:evil.pdf", "", ".", "old", "old//acme.pdf", "none.pdf" })
            Expect.Refused("No resume called", () => Store.ResumeFile(name));
        var job = app.Accepted();
        Expect.Refused("No resume called", () => Store.AddApplication(job, "none.pdf"));
    }

    [Fact]
    public void ALinkCannotLeadOutOfTheResumesFolder()
    {
        // Windows only lets administrators and developers make links.
        if (OperatingSystem.IsWindows()) return;
        Directory.CreateDirectory(Store.Folders.Resumes);
        Directory.CreateSymbolicLink(Path.Combine(Store.Folders.Resumes, "out"), app.Folder);
        Expect.Refused("No resume called", () => Store.ResumeFile("out/data.sqlite"));
    }

    // From accepted to sent

    [Fact]
    public async Task AJobGoesFromAcceptedToSent()
    {
        var job = app.Accepted();
        Assert.Equal(JobProgress.NeedsResume, app.Progress(job));
        Assert.Equal([job], app.Needing(AgentStep.Resume));
        await Expect.Refused("resume first", () => app.Prepare(job));

        Store.SaveResume(job, "{}");
        Assert.Equal(JobProgress.MakingResume, app.Progress(job));
        Assert.Empty(app.Needing(AgentStep.Resume));
        Store.FailResume(Store.ResumesToMake().Items[0].Id, ["Too long"]);
        Assert.Equal(JobProgress.ResumeProblem, app.Progress(job));
        Assert.Equal(["Too long"], Store.JobsNeeding(AgentStep.Resume).Items[0].ResumeProblems);
        app.MakeResume(job);
        var resume = Store.ResumeFor(job)!;
        Assert.Equal((ResumeState.Ready, 90), (resume.State, resume.PageFill));
        Assert.EndsWith($"-acme-software-engineer-2-{resume.Id}/Sam-Doe-Resume-Acme.pdf", resume.File);

        Assert.Equal(JobProgress.ResumeReady, app.Progress(job));
        Assert.Equal([job], app.Needing(AgentStep.Prepare));
        var draft = await app.Prepare(job);
        Assert.Equal(JobProgress.ToApprove, app.Progress(job));
        Assert.Empty(app.Needing(AgentStep.Submit));
        Expect.Refused("hasn't approved", () => Store.StartSubmission(job));
        Store.Approve([new(draft)]);
        Assert.Equal(JobProgress.Approved, app.Progress(job));
        Assert.Equal([job], app.Needing(AgentStep.Submit));

        var started = Store.StartSubmission(job);
        Assert.Equal([Answer], started.Answers);
        Assert.Equal(resume.File, started.Resume);
        Assert.Equal(JobProgress.Sending, app.Progress(job));
        Expect.Refused("Leave it alone", () => Store.StartSubmission(job));
        Assert.Equal(JobProgress.Applied, Store.FinishSubmission(job, SubmissionResult.Sent, "Thanks for applying").Progress);
        var application = Assert.Single(Store.Applications());
        Assert.Equal(resume.File, application.Resume);
        Assert.Contains("Thanks for applying", application.Notes);
        Assert.Empty(Store.Drafts());
        Assert.Equal(0, Store.Jobs(new()).Total);

        // Undoing it never leaves an approval behind.
        Store.RemoveApplication(application.Id);
        Assert.Equal(JobProgress.ToApprove, app.Progress(job));
    }

    [Fact]
    public void AgentsFindAnApplicationByItsCompanyTitleOrNotes()
    {
        var application = Store.AddApplication(app.Accepted(), notes: "Sent by an agent.");
        var company = application.Company.ToUpperInvariant();
        Assert.Single(Store.SearchApplications($"{application.Title.Split(' ')[0]} {company}"));
        Assert.Single(Store.SearchApplications(""));
        Assert.Empty(Store.SearchApplications($"{company} nothing"));
        Assert.Empty(Store.SearchApplications("Email 20", ApplicationList.All));
        Store.ChangeApplication(application.Id, outcome: Outcome.NoInterview, notes: $"{application.Notes}\nEmail 2026-03-14: Turned down.");
        Assert.Single(Store.SearchApplications("Email 20", ApplicationList.All));
        Assert.Empty(Store.SearchApplications(company));
    }

    [Fact]
    public async Task TheUserAnswersWhatIsMissing()
    {
        var job = app.Accepted();
        app.MakeResume(job);
        var draft = await app.Prepare(job, null, Notice, new("Pronouns?", Required: false));
        Assert.Equal(JobProgress.NeedsYou, app.Progress(job));
        Assert.Equal("Answer 2 questions", draft.LeftToDo);
        Expect.Refused("has changed", () => Store.Approve([new(draft)]));
        var old = new ShownDraft(draft);
        draft = Store.AnswerDraft(old, new Dictionary<string, string> { ["Notice period?"] = "", ["Pronouns?"] = "" });
        Assert.Equal(["Notice period?"], draft.Missing.Select(missing => missing.Question));
        Expect.Refused("has changed", () => Store.AnswerDraft(old, new Dictionary<string, string>()));
        draft = Store.AnswerDraft(new(draft), new Dictionary<string, string> { ["notice period"] = "None", [Answer.Question] = "Yes, I am" });
        Assert.Equal(DraftState.Ready, draft.State);
        Assert.Equal(["Yes, I am", "None"], draft.Answers.Select(answer => answer.Answer));
        Assert.All(draft.Answers, answer => Assert.Equal(AnswerSource.User, answer.Source));
        Assert.Equal([Answer.Question, "Notice period?"], Store.SavedAnswers().Select(answer => answer.Question).Order());
        // Preparing it again keeps the user's words.
        var again = await app.Prepare(job, null, Notice);
        Assert.Empty(again.Missing);
        Assert.Equal(["Yes, I am", "None"], again.Answers.Select(answer => answer.Answer));
    }

    [Fact]
    public async Task AJobNeedsNoDecisionOrRatingToBeSent()
    {
        Store.SavePostings([Posting(1)]);
        var job = app.Id(1);
        Assert.Equal(JobStatus.New, Store.Job(job).Status);
        Assert.Equal([job], app.Needing(AgentStep.Resume));
        app.MakeResume(job);
        // It isn't to review any more, so no agent turns it down halfway. Nobody decided on it either.
        Assert.Empty(app.Queue(JobList.New));
        Assert.Equal((JobStatus.Accepted, null), (Store.Job(job).Status, Store.Job(job).DecidedBy));
        Assert.Equal([job], app.Needing(AgentStep.Prepare));
        var draft = await app.Prepare(job);
        Expect.Refused("hasn't approved", () => Store.StartSubmission(job));
        Store.Approve([new(draft)]);
        Assert.Equal([job], app.Needing(AgentStep.Submit));
        Store.StartSubmission(job);
        Assert.Equal(JobProgress.Applied, Store.FinishSubmission(job, SubmissionResult.Sent, "Thanks").Progress);
        Assert.Equal(0, Store.Job(job).Fit);
    }

    [Fact]
    public void ResumesAreMadeForTheBestFitFirst()
    {
        Store.SavePostings([.. Enumerable.Range(1, 8).Select(n => Posting(n, company: $"Company {n}")), .. Enumerable.Range(11, 13).Select(n => Posting(n, company: "Big"))]);
        foreach (var (n, fit) in new[] { (1, 3), (2, 5), (3, 2), (4, 4), (5, 1), (6, 5), (7, 4) }) Store.Rate(app.Id(n), fit, Decider.Agent);
        Store.Judge(app.Id(5), true, Decider.User);
        Store.Judge(app.Id(2), true, Decider.Agent, rank: 4);
        Store.Judge(app.Id(6), false, Decider.User);
        // The user's pick comes first, bad fits stay out, and of a company's unrated jobs only twelve are in play.
        Assert.Equal(new[] { 5, 2, 7, 4, 1 }.Concat(Enumerable.Range(12, 12).Reverse()).Append(8).Select(app.Id), app.Needing(AgentStep.Resume));
        Expect.Refused("turned down", () => Store.SaveResume(app.Id(6), "{}"));
        // What was started goes before everything, and a bad fit can have a resume when the user asks for one.
        app.MakeResume(app.Id(3), Verdict.Improve);
        Assert.Equal(app.Id(3), app.Needing(AgentStep.Resume)[0]);
    }

    [Fact]
    public async Task AnApprovalCoversOnlyWhatWasShown()
    {
        var job = app.Accepted();
        app.MakeResume(job);
        var old = await app.Prepare(job);
        var changed = await app.Prepare(job, [Answer with { Answer = "Of course" }]);
        Expect.Refused("has changed", () => Store.Approve([new(old)]));
        Store.Approve([new(changed)]);
        app.MakeResume(job);
        Assert.Equal(JobProgress.ToApprove, app.Progress(job));
        Expect.Refused("has changed", () => Store.Approve([new(changed)]));
        Store.Approve([new(Store.Drafts()[0])]);
        Store.SendBackResume(job, "Mention MCP");
        Assert.Equal(JobProgress.NeedsResume, app.Progress(job));
        Assert.Equal("Mention MCP", Store.JobsNeeding(AgentStep.Resume).Items[0].ResumeFeedback);
        Expect.Refused("hasn't approved", () => Store.StartSubmission(job));
        // The wish stays with the next version, until one is finished.
        Assert.Equal("Mention MCP", Store.SaveResume(job, "{}").Feedback);
    }

    [Fact]
    public async Task ABatchIsApprovedWholeOrNotAtAll()
    {
        long[] jobs = [app.Accepted(1), app.Accepted(2)];
        foreach (var job in jobs) app.MakeResume(job);
        var (first, second) = (await app.Prepare(jobs[0]), await app.Prepare(jobs[1]));
        Expect.Refused("has changed", () => Store.Approve([new(first), new(jobs[1], 9)]));
        Assert.All(jobs, job => Assert.Equal(JobProgress.ToApprove, app.Progress(job)));
        Store.Approve([new(first), new(second)]);
        Assert.Equal(DraftState.Ready, Store.TakeBackApproval(jobs[0]).State);
        Expect.Refused("Too late", () => Store.TakeBackApproval(jobs[0]));
        Store.Judge(jobs[1], false, Decider.User);
        Assert.Empty(app.Needing(AgentStep.Submit));
        Expect.Refused("turned down", () => Store.StartSubmission(jobs[1]));
    }

    [Fact]
    public async Task AnUnknownResultIsNeverSentAgainByAnAgent()
    {
        var job = await app.Approved();
        Store.StartSubmission(job);
        Store.FinishSubmission(job, SubmissionResult.Unknown, "The page went blank");
        Assert.Equal(JobProgress.CheckSent, app.Progress(job));
        Assert.Empty(app.Needing(AgentStep.Submit));
        Expect.Refused("Leave it alone", () => Store.StartSubmission(job));
        Expect.Refused("Leave it alone", () => Store.SaveResume(job, "{}"));
        await Expect.Refused("Leave it alone", () => app.Prepare(job));
        Expect.Refused("isn't being sent", () => Store.FinishSubmission(job, SubmissionResult.Sent, "x"));
        Assert.Single(Store.Drafts());
        Store.SettleSubmission(job, sent: false);
        Assert.Equal(JobProgress.ToApprove, app.Progress(job));
    }

    [Fact]
    public async Task ARunThatStoppedHalfwayHasToBeChecked()
    {
        var job = await app.Approved();
        Store.StartSubmission(job);
        Expect.Refused("nothing to check", () => Store.SettleSubmission(job, sent: true));
        app.Wait(TimeSpan.FromMinutes(31));
        Assert.Equal(JobProgress.CheckSent, app.Progress(job));
        Store.SettleSubmission(job, sent: true);
        Assert.Equal(JobProgress.Applied, app.Progress(job));
        Assert.Single(Store.Applications());
    }

    [Fact]
    public async Task AnApplicationThatCouldNotBeSentComesBack()
    {
        long[] jobs = [await app.Approved(1), await app.Approved(2), await app.Approved(3)];
        foreach (var job in jobs) Store.StartSubmission(job);
        Store.FinishSubmission(jobs[0], SubmissionResult.NotSent, "New question", [Notice]);
        Store.FinishSubmission(jobs[1], SubmissionResult.NotSent, "A CAPTCHA", blocked: true);
        Store.FinishSubmission(jobs[2], SubmissionResult.NotSent, "The site was down");
        Assert.Equal([JobProgress.NeedsYou, JobProgress.NeedsYou, JobProgress.ToApprove], jobs.Select(app.Progress));
        Assert.Empty(Store.Applications(ApplicationList.All));
        Store.DiscardDraft(jobs[1]);
        Assert.Equal(JobProgress.ResumeReady, app.Progress(jobs[1]));
    }

    [Fact]
    public async Task EveryApplicationThatWaitsSaysWhatItNeeds()
    {
        long[] jobs = [await app.Approved(1), await app.Approved(2), await app.Approved(3), await app.Approved(4), await app.Approved(5)];
        foreach (var job in jobs[..4]) Store.StartSubmission(job);
        Store.FinishSubmission(jobs[0], SubmissionResult.Unknown, "The page went blank");
        Store.FinishSubmission(jobs[1], SubmissionResult.NotSent, "New question", [Notice]);
        // The agent's word counts for more than the text, and a blocker for more than a question.
        Store.FinishSubmission(jobs[2], SubmissionResult.NotSent, "Sign in first", [Notice], blockerKind: Attention.ApplicationLimit);
        Store.FinishSubmission(jobs[3], SubmissionResult.NotSent, "Sign in first", blocked: true);
        Attention?[] needs = [Attention.CheckSent, Attention.Questions, Attention.ApplicationLimit, Attention.AccountNeeded, null];
        Assert.Equal(needs, jobs.Select(job => Store.Job(job).Attention));
        Assert.Equal(needs, jobs.Select(job => Store.Draft(job).Attention));

        var query = new JobQuery(JobList.All) { Stage = JobStage.NeedsAttention, Sort = JobSort.Progress };
        Assert.Equal([4, 3, 2, 1], app.Queue(query));
        Assert.Equal(4, Store.JobsPerStage()[JobStage.NeedsAttention]);
        Assert.Equal([jobs[3], jobs[2], jobs[1], jobs[4], jobs[0]], Store.Drafts().OrderBy(draft => draft.Standing).Select(draft => draft.JobId));
        Assert.Equal([2], app.Queue(query with { Attention = Attention.Questions }));

        // Preparing it again takes the old kind away.
        Assert.Null((await app.Prepare(jobs[3])).Attention);
        await Expect.Refused("in the way", () => Store.SaveDraft(jobs[3], "https://a.com", [Answer], blockerKind: Attention.Other));
    }

    [Fact]
    public async Task ApplyingByHandWhileAnAgentSends()
    {
        var job = await app.Approved();
        Store.StartSubmission(job);
        Store.AddApplication(job);
        Store.FinishSubmission(job, SubmissionResult.Sent, "Thanks");
        Assert.Single(Store.Applications());
    }

    [Fact]
    public async Task ApplicationsAtTheSameCompanyAreCounted()
    {
        await app.Approved(1);
        var second = app.Accepted(2, "ACME");
        app.Accepted(3, "Beta");
        var counts = Store.JobsNeeding(AgentStep.Resume).Items.ToDictionary(ready => ready.Job.Id, ready => ready.OthersAtCompany);
        Assert.Equal((1, 1), (counts[second], counts.Values.Sum()));
    }

    [Fact]
    public void AnUnwritableResumeFolderIsReported()
    {
        File.WriteAllText(Store.Folders.Resumes, "");
        var job = app.Accepted();
        app.MakeResume(job);
        Assert.Equal(JobProgress.ResumeProblem, app.Progress(job));
        Assert.Contains("can't write", Store.ResumeFor(job)!.Problems[0]);
    }

    [Fact]
    public void BadResumesAreRefused()
    {
        var job = app.Accepted();
        Expect.Refused("JSON", () => Store.SaveResume(job, "[1]"));
        Expect.Refused("JSON", () => Store.SaveResume(job, "{"));
        var id = Store.SaveResume(job, "{}").Id;
        Expect.Refused("isn't a PDF", () => Store.FinishResume(id, "<html>"u8.ToArray(), null));
        Expect.Refused("problems", () => Store.FailResume(id, []));
        Assert.Equal(JobProgress.MakingResume, app.Progress(job));
    }

    [Fact]
    public void ANameWithAccentsGivesAReadableFileName()
    {
        Store.SaveDocument(PersonalDocument.Experience, Experience.Replace("Sam Doe", "Zoë Núñez"));
        var job = app.Accepted(1, "Käse & Co.");
        app.MakeResume(job);
        Assert.EndsWith("/Zoe-Nunez-Resume-K-se-Co.pdf", Store.ResumeFor(job)!.File);
    }

    [Fact]
    public void SortingAndFilteringByProgress()
    {
        var first = app.Accepted(1);
        app.Accepted(2);
        app.MakeResume(first);
        var query = new JobQuery { Sort = JobSort.Progress };
        Assert.Equal([2, 1], app.Queue(query));
        Assert.Equal([1, 2], app.Queue(query with { Descending = true }));
        Assert.Equal([1], app.Queue(query with { Progress = JobProgress.ResumeReady }));
    }

    [Fact]
    public async Task PrivateRepositoriesAreNeverLinked()
    {
        using var app = new Installation(links: new(url =>
            url.AbsolutePath.Contains("down") ? throw new HttpRequestException() : Task.FromResult(url.AbsolutePath.Contains("open") ? 200 : 404)));
        var job = app.Accepted();
        app.MakeResume(job);
        Task Save(string text) => app.Prepare(job, [new("Links?", text, AnswerSource.Written)]);
        await Expect.Refused("me/secret, me/down:", () => Save("https://github.com/me/open, https://github.com/me/secret, and github.com/me/down."));
        await Save("https://github.com/me/open.git, my profile https://github.com/me, and Secret, which is private");
    }
}
