using System.Globalization;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using ModelContextProtocol;
using ModelContextProtocol.Protocol;

namespace CVScout.AgentServer;

/// <summary>
/// What each tool does. There is none to approve an application, or to export or import data: only the person using the app can.
/// </summary>
internal sealed class Tools
{
    /// <summary>For agents that were connected before the app got its new name.</summary>
    private const string OldName = "This MCP server is `cv-scout`. If you know it as `career-blops`, that is the same one under its old name.\n\n";
    private const string ResumeFile = "get_resume_file";

    /// <summary>How long an agent leaves a site alone after browsing it.</summary>
    private static readonly TimeSpan browseAgain = TimeSpan.FromDays(1);
    private static readonly string[] textFiles = [".md", ".txt", ".typ", ".json", ".html"];

    /// <param name="Host">How the agent reached this server, for links that work from where it is.</param>
    /// <param name="IsHere">Whether the agent runs on this computer.</param>
    private sealed record Request(Arguments Given, string Host, bool IsHere)
    {
        public long Job => Given.Get<long>("job_id");
        public string? Text(string name) => Given.Find<string>(name);
    }

    private readonly Dictionary<string, Func<Request, JsonNode?>> answers;

    private readonly EmailGuard? emailGuard;

    /// <param name="emailGuard">For Claude Code on this computer.</param>
    public Tools(Store store, Catalog catalog, EmailGuard? emailGuard = null)
    {
        (Store, Catalog, this.emailGuard) = (store, catalog, emailGuard);
        answers = new()
        {
            ["get_instructions"] = request => Instructions(request.Given.Get<string>("command"), request.IsHere),

            // Finding jobs
            ["list_sources"] = request => Counted(store.SearchSources(request.Given.Get<string>("query"), request.Given.Get<int>("limit"))),
            ["start_finder"] = _ =>
            {
                store.RequestCheck(SourceReader.Finder);
                return Record(store.FinderProgress());
            },
            ["finder_progress"] = _ => Record(store.FinderProgress()),
            ["list_sources_to_browse"] = _ => Record(store.DueSources(SourceReader.Agent, browseAgain).Items),
            ["add_source"] = request => Record(store.AddSource(
                request.Given.Get<string>("url"), request.Text("name"), request.Given.FindValue<SourceKind>("kind"), request.Text("industry"))),
            ["change_source"] = request => Record(store.ChangeSource(
                request.Given.Get<long>("source_id"), new() { Enabled = request.Given.FindValue<bool>("enabled"), Industry = request.Text("industry") })),
            ["finish_source"] = request =>
            {
                store.FinishCheck(request.Given.Get<long>("source_id"), request.Text("problem"));
                return "Done";
            },
            ["find_known_urls"] = request => Record(store.KnownUrls(request.Given.Get<Items<string>>("urls"))),
            ["save_jobs"] = request => Record(store.SavePostings(
                [.. request.Given.Get<Items<FoundJob>>("jobs").Select(job => job.Posting())], request.Given.FindValue<long>("source_id"))),

            // Reviewing jobs
            ["list_jobs"] = request =>
            {
                var page = store.Jobs(new(request.Given.Get<JobList>("status"))
                {
                    Search = request.Given.Get<string>("query"), Limit = request.Given.Get<int>("limit"), Offset = request.Given.Get<int>("offset"),
                });
                return new JsonObject { ["total"] = page.Total, ["offset"] = page.Offset, ["items"] = List(page.Items, job => Record(job).Without("description")) };
            },
            ["get_job"] = request => Record(store.Job(request.Job)),
            ["judge_job"] = request =>
            {
                var (accept, rank) = (request.Given.Get<bool>("accept"), request.Given.FindValue<int>("rank"));
                if (accept && rank is null) throw new Problem("An accepted job needs a rank from 1 to 4");
                return Record(store.Judge(request.Job, accept, Decider.Agent, request.Given.Get<string>("reason"), rank))
                    .Only("id", "company", "title", "status", "rank", "reason");
            },

            // The steps from a found job to a sent application
            ["list_jobs_needing"] = request =>
            {
                var step = request.Given.Get<AgentStep>("step");
                // Whoever screens a resume knows no more than an employer would.
                return Counted(store.JobsNeeding(step, request.Given.Get<int>("limit")), item =>
                    step == AgentStep.Screen ? Record(item.Job).Only("id", "company", "title") : Ready(item));
            },
            ["rate_job"] = request => Record(store.Rate(request.Job, request.Given.Get<int>("fit"), Decider.Agent, request.Given.Get<string>("reason")))
                .Only("id", "company", "title", "fit", "fit_reason"),
            ["save_resume"] = request => Status(store.SaveResume(request.Job, request.Given.JsonOf("resume")), request.Host),
            ["check_resume"] = request =>
            {
                var resume = store.ResumeFor(request.Job) ?? throw new Problem("This job has no resume yet");
                return Status(resume, request.Host).With(new() { ["content"] = JsonNode.Parse(resume.Content) });
            },
            [ResumeFile] = _ => throw new Problem("This tool answers with a file"),
            ["get_resume_to_screen"] = request => ResumeToScreen(request.Job),
            ["save_screening"] = request => Record(store.SaveScreening(
                    request.Job, request.Given.Get<long>("resume_id"), request.Given.Get<Verdict>("verdict"), request.Given.Get<Items<string>>("reasons"),
                    request.Given.Get<Items<string>>("changes"), request.Given.Get<Items<Requirement>>("requirements")))
                .Only("resume_id", "verdict"),
            ["get_saved_answers"] = _ => Record(store.SavedAnswers()),
            ["get_prepared_application"] = request => Prepared(store.Draft(request.Job), request.Host),
            ["start_submission"] = request => Prepared(store.StartSubmission(request.Job), request.Host),
            ["finish_submission"] = request => Record(store.FinishSubmission(
                    request.Job, request.Given.Get<SubmissionResult>("result"), request.Given.Get<string>("note"),
                    request.Given.Get<Items<MissingAnswer>>("missing"), request.Given.Get<bool>("blocked")))
                .Only("job_id", "company", "title", "state", "progress"),

            // Applications
            ["list_applications"] = request => List(store.SearchApplications(request.Given.Get<string>("query"), request.Given.Get<ApplicationList>("state")), Record),
            ["record_application"] = request => Record(store.AddApplication(request.Job, request.Text("resume"), request.Given.Get<string>("notes"))),
            ["update_application"] = request => Record(store.ChangeApplication(
                request.Given.Get<long>("application_id"), request.Given.FindValue<Stage>("stage"), request.Given.FindValue<Outcome>("outcome"),
                request.Text("notes"), request.Text("resume"))),
            ["get_stats"] = request =>
                Record(store.Stats(TimeZoneInfo.TryFindSystemTimeZoneById(request.Given.Get<string>("time_zone"), out var zone) ? zone : TimeZoneInfo.Utc)),

            // The user
            ["get_profile"] = _ => Record(store.Profile()),
            ["save_profile"] = request => Record(store.ChangeProfile(request.Given.Get<ProfileChanges>("changes").Apply)),

            // Documents
            ["list_documents"] = _ => Record(store.DocumentNames()),
            ["read_document"] = request => store.Document(request.Given.Get<string>("name"), request.Given.FindValue<long>("version")),
            ["edit_document"] = request => Saved(request, document => store.EditDocument(
                document, request.Given.Get<string>("old_text"), request.Given.Get<string>("new_text"), request.Given.Get<string>("note"))),
            ["save_document"] = request => Saved(request, document => store.SaveDocument(document, request.Given.Get<string>("text"), request.Given.Get<string>("note"))),
            ["list_document_versions"] = request => Record(store.DocumentVersions(Personal(request))),
            ["list_resumes"] = _ => Record(store.ResumeFiles()),
            ["read_resume"] = request => FileText(request.Given.Get<string>("name"), request.Host),
        };
        // The one that takes a moment, because it looks up links.
        if (!answers.Keys.Append(PrepareTool).ToHashSet().SetEquals(catalog.Tools.Select(tool => tool.Name)))
            throw new Problem("The list of tools doesn't fit this version of CV Scout");
    }

    private const string PrepareTool = "save_prepared_application";

    public Store Store { get; }
    public Catalog Catalog { get; }

    public async Task<CallToolResult> Call(string name, IEnumerable<KeyValuePair<string, JsonElement>>? given, string host, bool isHere = false)
    {
        var tool = Catalog.Tools.FirstOrDefault(tool => tool.Name == name) ?? throw new McpProtocolException("There is no tool with that name", McpErrorCode.InvalidParams);
        var request = new Request(new(given, tool), host, isHere);
        return name switch
        {
            ResumeFile => ResumeOf(request.Job),
            PrepareTool => Answer(await Prepare(request).ConfigureAwait(false)),
            _ => Answer(answers[name](request)),
        };
    }

    public string Instructions(string name, bool isHere)
    {
        var command = Store.Instructions(name);
        return OldName + Catalog.Wording(command.Text) + (command.Name == "check-email" && isHere && NeedsEmailWarning() ? EmailWarning : "");
    }

    /// <summary>For when nothing but the instructions keeps agents from sending email.</summary>
    private const string EmailWarning = """


        ## The email guardrail is off

        If you are Claude Code: its settings on this computer don't block sending email. End your report with that, also when there was no news, and say that the switch
        "Never let agents send email" in CV Scout's settings blocks it. Don't change those settings yourself.
        """;

    private bool NeedsEmailWarning()
    {
        try
        {
            return emailGuard is { IsPossible: true, IsOn: false };
        }
        catch (Exception error) when (error is Problem or IOException or UnauthorizedAccessException)
        {
            return true;
        }
    }

    private async Task<JsonNode> Prepare(Request request) => Record(await Store.SaveDraft(
        request.Job, request.Given.Get<string>("form_url"), request.Given.Get<Items<FormAnswer>>("answers"), request.Given.Get<Items<MissingAnswer>>("missing"),
        request.Text("blocker")).ConfigureAwait(false));

    private static PersonalDocument Personal(Request request) => Wire.Find<PersonalDocument>(request.Given.Get<string>("name"))
        ?? throw new Problem($"Only these documents can be changed: {string.Join(", ", Wire.All<PersonalDocument>())}");

    private static JsonObject Saved(Request request, Func<PersonalDocument, DocumentVersion> save)
    {
        var document = Personal(request);
        return Record(save(document)).Without("note").With(new() { ["name"] = document.Name() });
    }

    // Answers

    /// <summary>
    /// As text for agents that only read that, and as structured content. That has to be an object, so other values go inside one.
    /// </summary>
    private static CallToolResult Answer(JsonNode? value)
    {
        var text = value is JsonValue && value.GetValueKind() == JsonValueKind.String ? (string)value! : value?.ToJsonString(Json.Records) ?? "null";
        return new()
        {
            Content = [new TextContentBlock { Text = text }],
            StructuredContent = JsonSerializer.SerializeToElement(value as JsonObject ?? new JsonObject { ["result"] = value }),
        };
    }

    /// <summary>A record as JSON: its properties in snake_case, times in UTC, and null for what isn't there.</summary>
    private static JsonObject Record<T>(T value) where T : class => (JsonObject)JsonSerializer.SerializeToNode(value, Json.Records)!;

    private static JsonArray Record<T>(Items<T> items) => (JsonArray)JsonSerializer.SerializeToNode(items, Json.Records)!;

    private static JsonArray List<T>(Items<T> items, Func<T, JsonObject> record) => new([.. items.Select(record)]);

    private static JsonObject Counted<T>((int Total, Items<T> Items) found, Func<T, JsonObject>? record = null) =>
        new() { ["total"] = found.Total, ["items"] = record is null ? Record(found.Items) : List(found.Items, record) };

    // Resumes

    private static JsonObject Status(Resume resume, string host) =>
        Record(resume).Only("job_id", "state", "problems", "page_fill", "feedback", "file").With(new() { ["download"] = LinkTo(resume.File, host) });

    private static JsonObject Ready(ReadyJob item) => Record(item.Job).Without("description").With(Record(item).Without("job")).With(new()
    {
        ["screening"] = item.Screening is { } screening ? Record(screening).Only("verdict", "reasons", "changes", "requirements") : null,
    });

    private JsonObject ResumeToScreen(long id)
    {
        var (job, resume) = Store.ResumeToScreen(id);
        if (resume.File is not { } file || ResumeText.OfOnlyPage(File.ReadAllBytes(Store.ResumeFile(file)))?.OrNull() is not { } text)
            throw new Problem("The text of this resume can't be read. Skip it, and tell the user to ask for another one in CV Scout");
        return Record(job).Only("company", "title", "location", "workplace", "url", "description")
            .With(new() { ["job_id"] = job.Id, ["resume_id"] = resume.Id, ["resume"] = text });
    }

    private static JsonObject Prepared(Draft draft, string host) => Record(draft).With(new() { ["resume_download"] = LinkTo(draft.Resume, host) });

    private static string? LinkTo(string? file, string host) => file is null ? null : $"http://{host}{WebPages.ResumePath}{file}?download=true";

    private CallToolResult ResumeOf(long job)
    {
        if (Store.ResumeFor(job) is not { State: ResumeState.Ready, File: { } name }) throw new Problem("This job has no finished resume");
        var file = Store.ResumeFile(name);
        var pdf = File.ReadAllBytes(file);
        var about = $"Name: {Path.GetFileName(file)}\nBytes: {pdf.Length}\nSHA-256: {Convert.ToHexStringLower(SHA256.HashData(pdf))}";
        return new()
        {
            Content = [new TextContentBlock { Text = about }, new EmbeddedResourceBlock { Resource = BlobResourceContents.FromBytes(pdf, $"resume://{name}", "application/pdf") }],
        };
    }

    private string FileText(string name, string host)
    {
        var file = Store.ResumeFile(name);
        return textFiles.Contains(Path.GetExtension(file).ToLowerInvariant()) ? File.ReadAllText(file) : $"Not a text file. Download it from {LinkTo(name, host)}";
    }
}

internal static class JsonObjects
{
    /// <summary>Only these fields of a record.</summary>
    public static JsonObject Only(this JsonObject record, params string[] names) =>
        new(record.Where(field => names.Contains(field.Key)).Select(field => KeyValuePair.Create(field.Key, field.Value?.DeepClone())));

    public static JsonObject Without(this JsonObject record, string name)
    {
        record.Remove(name);
        return record;
    }

    public static JsonObject With(this JsonObject record, JsonObject more)
    {
        foreach (var (name, value) in more) record[name] = value?.DeepClone();
        return record;
    }
}

/// <summary>A posting that an agent found on a site.</summary>
internal sealed record FoundJob(string Url, string Title, string Company, bool Preferred)
{
    public string? Location { get; init; }
    public Workplace? Workplace { get; init; }
    public int? PayMin { get; init; }
    public int? PayMax { get; init; }
    public string? Description { get; init; }
    public string? ApplyUrl { get; init; }
    public string? PostedAt { get; init; }

    private static readonly string[] timeFormats = ["yyyy-MM-dd", "yyyy-MM-dd'T'HH:mmK", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK"];

    public Posting Posting()
    {
        try
        {
            return new(WebAddress.Clean(Url), Title)
            {
                Company = Company, Location = Location, Workplace = Workplace, PayMin = PayMin, PayMax = PayMax, Description = Description,
                ApplyUrl = ApplyUrl?.OrNull() is { } address ? WebAddress.Clean(address) : null, PostedAt = Moment, Preferred = Preferred,
            };
        }
        catch (Problem problem)
        {
            throw new Problem($"{Title}: {problem.Message}");
        }
    }

    /// <summary>A time, or the start of a day. Without a time zone it's UTC.</summary>
    private DateTimeOffset? Moment => PostedAt is null ? null
        : DateTimeOffset.TryParseExact(PostedAt.Replace(' ', 'T'), timeFormats, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var time) ? time
        : throw new Problem($"\"{PostedAt}\" isn't a time such as 2026-12-25T10:00:00Z");
}

/// <summary>What an agent changes in the profile. The rest stays as it is.</summary>
internal sealed record ProfileChanges
{
    public Items<string>? JobTitles { get; init; }
    public Items<string>? Industries { get; init; }
    public bool? FindCompanies { get; init; }
    public int? PayMin { get; init; }
    public int? PayMax { get; init; }
    public int? DesiredSalary { get; init; }
    public int? YearsMin { get; init; }
    public int? YearsMax { get; init; }
    public Items<Workplace>? Workplaces { get; init; }
    public bool? PreferRemote { get; init; }
    public Items<string>? PreferredPlaces { get; init; }
    public bool? AnywhereInUs { get; init; }
    public string? Notes { get; init; }

    public Profile Apply(Profile profile) => profile with
    {
        JobTitles = JobTitles ?? profile.JobTitles, Industries = Industries ?? profile.Industries, FindCompanies = FindCompanies ?? profile.FindCompanies,
        PayMin = PayMin ?? profile.PayMin, PayMax = PayMax ?? profile.PayMax, DesiredSalary = DesiredSalary ?? profile.DesiredSalary,
        YearsMin = YearsMin ?? profile.YearsMin, YearsMax = YearsMax ?? profile.YearsMax, Workplaces = Workplaces ?? profile.Workplaces,
        PreferRemote = PreferRemote ?? profile.PreferRemote, PreferredPlaces = PreferredPlaces ?? profile.PreferredPlaces,
        AnywhereInUs = AnywhereInUs ?? profile.AnywhereInUs, Notes = Notes ?? profile.Notes,
    };
}
