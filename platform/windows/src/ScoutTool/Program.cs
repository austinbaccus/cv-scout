// For trying things out. Give it a folder of its own, never the app's.
//
// dotnet run --project src/ScoutTool -- <data folder>
//   Fills a new data folder with made-up jobs and applications. Open the app with it by setting CV_SCOUT_DATA.
// dotnet run --project src/ScoutTool -- serve <data folder> <port> [file.cvscout]
//   Runs only the MCP server, after importing the file if there is one.

using System.Reflection;
using CVScout.AgentServer;
using CVScout.Core;

var repository = Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>().First(data => data.Key == "Repository").Value!;

Store Open(string folder) => new(new(Path.Combine(folder, "cv-scout.sqlite"), Path.Combine(folder, "resumes"), repository));

if (args is ["serve", var place, var port, ..] && int.TryParse(port, out var number))
{
    using var served = Open(place);
    if (args.Length > 3) served.ImportEverything(args[3]);
    await using var server = await AgentServer.Start(served, Path.Combine(repository, "shared", "mcp.json"), "test", new(number), Console.WriteLine);
    Console.WriteLine($"Listening on http://127.0.0.1:{server.Port}/mcp");
    await Task.Delay(Timeout.Infinite);
}
if (args is not [var folder])
{
    Console.WriteLine("Usage: ScoutTool <data folder>, or ScoutTool serve <data folder> <port> [file.cvscout]");
    return 2;
}
if (File.Exists(Path.Combine(folder, "cv-scout.sqlite")))
{
    Console.WriteLine($"Stopped: there is already data in {folder}");
    return 1;
}
using var store = Open(folder);

string[] companies = ["Acme", "Globex", "Initech", "Hooli", "Stark Fab", "Wonka Labs", "Umbra Robotics", "Vandelay", "Cyberdyne", "Tyrell"];
string[] titles = ["Software Engineer", "Platform Engineer", "AI Engineer", "Embedded Software Engineer", "Backend Engineer"];
string[] places = ["Remote, US", "Denver, CO", "Austin, TX", "Reno, NV"];

foreach (var (n, company) in companies.Index())
{
    var source = store.AddSource($"https://jobs.lever.co/{company.ToLowerInvariant().Replace(' ', '-')}", company);
    var postings = Enumerable.Range(n * 24, 24).Select(id => new Posting($"{source.Url}/{id}", $"{titles[id % titles.Length]} {id}")
    {
        Location = places[id % places.Length], PayMin = id % 3 == 0 ? null : 90_000 + id * 500, PayMax = id % 3 == 0 ? null : 140_000 + id * 500,
        Description = $"We build things at {company}.\n\nYou'll work on them with us.", PostedAt = store.Now.AddHours(-4 * id), Preferred = id % 4 == 0,
        Score = id % 4,
    }).ToList();
    store.SavePostings(postings, source.Id, complete: true, listed: postings.Count);
}
var jobs = store.Jobs(new(JobList.All) { Limit = 400 }).Items;
foreach (var (n, job) in jobs.Take(46).Index())
{
    // Some were applied to without a resume from CV Scout.
    if (n % 3 != 2) store.FinishResume(store.SaveResume(job.Id, "{}").Id, "%PDF-1.7 made up"u8.ToArray(), pageFill: 94);
    var application = store.AddApplication(job.Id, appliedAt: store.Now.AddDays(-(n * n * 7 % 300)));
    if (n % 4 == 0) store.ChangeApplication(application.Id, stage: (Stage)(1 + n / 4 % 7));
    if (n % 8 == 0) store.ChangeApplication(application.Id, outcome: n == 24 ? Outcome.Offer : Outcome.NoOffer);
    if (n % 4 == 1) store.ChangeApplication(application.Id, outcome: Outcome.NoInterview);
}
foreach (var (n, job) in jobs.Skip(46).Take(20).Index())
{
    if (n < 6) store.Judge(job.Id, accept: false, Decider.Agent, "Asks for ten years of experience");
    else store.Rate(job.Id, 1 + n % 5, Decider.Agent, "Misses one requirement");
}
foreach (var job in jobs.TakeLast(12)) store.Judge(job.Id, accept: true, Decider.Agent, "Fits", rank: 2);

// Prepared applications in each state, so every page has something to show.
store.SaveDocument(PersonalDocument.Experience, """
    # Sam Doe: master experience document

    ## Contact

    | Field | Value |
    |---|---|
    | Name | Sam Doe |
    | Email | sam@example.com |
    | Phone | (555) 010-0000 |
    | Location | Reno, NV |

    ## Professional experience

    ### Acme: Software Engineer (2020 – 2024)

    - Built a **parts catalog** that 20 people use each day, see [the project](https://example.com).
    - Cut the time of the nightly import from 3 hours to 10 minutes.

    ## Education and university work

    ## Projects

    ## Skills
    """);
store.SaveDocument(PersonalDocument.RelevantJobs, "# Relevant jobs\n\n- Software and AI engineering, anywhere in the U.S.");
store.SaveDocument(PersonalDocument.ApplicationAnswers, "# Standard answers\n\n- Are you allowed to work in the U.S.? Yes.");
FormAnswer[] answers =
[
    new("Are you allowed to work in the U.S.?", "Yes", AnswerSource.ApplicationAnswers),
    new("Why do you want to work here?", "I like building tools that people use every day.", AnswerSource.Written),
];
Requirement[] shown =
[
    new("Builds tools that people use every day", Shown.Yes, Line: "Built a parts catalog that 20 people use each day"),
    new("Data pipelines", Shown.Weakly, Required: false, "Cut the time of the nightly import from 3 hours to 10 minutes"),
];
// Two resumes that didn't pass: an agent improves the first one, and the user decides about the second.
foreach (var (n, job) in jobs.TakeLast(12).Take(2).Index())
{
    var resume = store.SaveResume(job.Id, "{}");
    store.FinishResume(resume.Id, "%PDF-1.7 made up"u8.ToArray(), pageFill: 96);
    store.SaveScreening(job.Id, resume.Id, n == 0 ? Verdict.Improve : Verdict.Unqualified,
        [$"The posting requires {(n == 0 ? "Kubernetes" : "a security clearance")}, and the resume doesn't mention it."],
        n == 0 ? ["Show work with Kubernetes in a job"] : [],
        [.. shown, new(n == 0 ? "Kubernetes" : "An active security clearance", Shown.No)]);
}
foreach (var (n, job) in jobs.TakeLast(8).Index())
{
    store.Rate(job.Id, 1 + n % 5, Decider.Agent, "Asks for three years of experience");
    var resume = store.SaveResume(job.Id, "{}");
    if (n >= 6) continue;
    store.FinishResume(resume.Id, "%PDF-1.7 made up"u8.ToArray(), pageFill: 92);
    if (n >= 5) continue;
    store.SaveScreening(job.Id, resume.Id, Verdict.Interview, ["It shows everything the posting asks for."], requirements: shown);
    MissingAnswer[] missing = n == 0 ? [new("When can you start?", Options: ["Now", "In two weeks"], Why: "Only you know this")] : [];
    var draft = await store.SaveDraft(job.Id, $"{job.Url}/apply", answers, missing, n == 1 ? "The form has a captcha." : null, n == 1 ? Attention.AntiAi : null);
    if (n == 4) store.Approve([new(draft)]);
}
// Accounts on job sites: one that works, one that needs the user, and an application left to the user before agents could have one.
store.LetAgentsUseAccounts(true);
foreach (var (n, job) in jobs.SkipLast(12).TakeLast(3).Index())
{
    store.Judge(job.Id, accept: true, Decider.User);
    var resume = store.SaveResume(job.Id, "{}");
    store.FinishResume(resume.Id, "%PDF-1.7 made up"u8.ToArray(), pageFill: 95);
    store.SaveScreening(job.Id, resume.Id, Verdict.Interview, ["It shows everything the posting asks for."], requirements: shown);
    var draft = await store.SaveDraft(job.Id, $"https://careers{n}.example.com/jobs/{job.Id}/apply", answers, [],
        n == 2 ? "The site wants an account before the form opens." : null, n == 2 ? Attention.AccountNeeded : null);
    if (n == 2) continue;
    store.Approve([new(draft)]);
    store.StartSubmission(job.Id);
    store.AccountToUse(job.Id);
    store.SaveAccount(job.Id, n == 0 ? AccountState.Working : AccountState.Locked, n == 0 ? null : "The site says that the account is locked after too many tries.");
    store.FinishSubmission(job.Id, n == 0 ? SubmissionResult.Sent : SubmissionResult.NotSent, n == 0 ? "Thank you for applying." : "The account is locked.",
        blocked: n == 1, blockerKind: n == 1 ? Attention.AccountNeeded : null);
}
Console.WriteLine($"Filled {folder}");
return 0;
