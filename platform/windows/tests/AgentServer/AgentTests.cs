using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using CVScout.AgentServer;
using ModelContextProtocol;
using ModelContextProtocol.Protocol;
using UglyToad.PdfPig.Content;
using UglyToad.PdfPig.Fonts.Standard14Fonts;
using UglyToad.PdfPig.Writer;
using Server = CVScout.AgentServer.AgentServer;

namespace CVScout.Tests.AgentServer;

/// <summary>Records with one accepted job, whose resume is ready.</summary>
public abstract class AgentTests : IDisposable
{
    protected static readonly string catalog = Path.Combine(Installation.Repository, "shared", "mcp.json");
    private protected readonly Installation installation = new(links: new(_ => Task.FromResult(200)));
    protected Store Store => installation.Store;
    protected long Job { get; }

    protected AgentTests()
    {
        Store.SavePostings([new("https://acme.com/1", "Engineer") { Company = "Acme", Description = "Build things" }]);
        Job = Store.Judge(installation.Id(1), true, Decider.User, "Fits", 1).Id;
        installation.MakeResume(Job);
    }

    public void Dispose()
    {
        installation.Dispose();
        GC.SuppressFinalize(this);
    }
}

public sealed class ToolTests : AgentTests
{
    private readonly Tools tools;

    public ToolTests() => tools = new(Store, new(catalog));

    private Task<CallToolResult> Ask(string tool, object? given, string host = "pc.local:8080") =>
        tools.Call(tool, given is null ? null : JsonSerializer.SerializeToElement(given).EnumerateObject().Select(argument => KeyValuePair.Create(argument.Name, argument.Value)), host);

    private async Task<JsonNode> Call(string tool, object? given = null) => JsonObject.Create((await Ask(tool, given)).StructuredContent!.Value)!;

    private Task Refused(string problem, string tool, object? given = null) => Expect.Refused(problem, () => Ask(tool, given));

    [Fact]
    public void ThereIsNoToolToApproveExportOrImport()
    {
        Assert.Equal(40, tools.Catalog.Tools.Count);
        Assert.DoesNotContain(tools.Catalog.Tools, tool => tool.Name.Contains("approve") || tool.Name.Contains("port"));
        Assert.DoesNotContain("website", tools.Catalog.Instructions);
    }

    [Fact]
    public async Task OnlyWhatTheUserApprovedIsHandedOutAndOnlyOnce()
    {
        var saved = await Call("save_prepared_application", new
        {
            job_id = Job, form_url = "https://acme.com/f", answers = new[] { new { question = "Name", answer = "Sam", source = "experience" } },
        });
        Assert.Equal("to_approve", (string?)saved["progress"]);
        await Refused("The user hasn't approved this application. Don't send it", "start_submission", new { job_id = Job });

        Store.Approve([new(Store.Draft(Job))]);
        var handed = await Call("start_submission", new { job_id = Job });
        Assert.Equal(("sending", "Sam"), ((string?)handed["state"], (string?)handed["answers"]![0]!["answer"]));
        Assert.StartsWith("http://pc.local:8080/api/resumes/", (string?)handed["resume_download"]);
        await Refused("", "start_submission", new { job_id = Job });

        Assert.Equal("applied", (string?)(await Call("finish_submission", new { job_id = Job, result = "sent", note = "Thanks!" }))["progress"]);
        var application = (await Call("list_applications"))["result"]![0]!;
        Assert.Equal(["at", "outcome", "stage"], application["events"]![0]!.AsObject().Select(field => field.Key).Order());
    }

    [Fact]
    public async Task AnAccountComesWithTheNameOfItsPasswordOnly()
    {
        await Call("save_prepared_application", new
        {
            job_id = Job, form_url = "https://careers.acme.com/x", answers = new[] { new { question = "Name", answer = "Sam", source = "experience" } },
        });
        Assert.False((bool)(await Call("list_jobs_needing", new { step = "submit" }))["may_use_accounts"]!);
        Assert.False((await Call("list_jobs_needing", new { step = "rate" })).AsObject().ContainsKey("may_use_accounts"));
        Store.LetAgentsUseAccounts(true);
        var list = await Call("list_jobs_needing", new { step = "submit" });
        Assert.True((bool)list["may_use_accounts"]!);
        Assert.Contains("linkedin.com", list["no_accounts_on"]!.AsArray().Select(site => (string)site!));
        await Refused("being sent", "get_site_account", new { job_id = Job });
        Store.Approve([new(Store.Draft(Job))]);
        await Call("start_submission", new { job_id = Job });

        var given = (await Call("get_site_account", new { job_id = Job, sign_in_url = "https://login.acme.com/in" })).AsObject();
        Assert.Equal(["confirmation_links", "email", "note", "password", "site", "state", "username"], given.Select(field => field.Key).Order());
        Assert.Equal("new", (string?)given["state"]);
        Assert.StartsWith("CV_SCOUT_PASSWORD_", (string?)given["password"]);
        Assert.DoesNotContain(Store.PasswordOf(Store.SiteAccounts()[0].Id), given.ToJsonString());
        Assert.Equal("""{"site":"login.acme.com","username":"sam","state":"waiting","note":null}""",
            (await Call("save_site_account", new { job_id = Job, state = "waiting", username = "sam" })).ToJsonString());
        await Refused("", "save_site_account", new { job_id = Job, state = "new" });
    }

    [Fact]
    public async Task AResumeIsScreenedWithOnlyWhatAnEmployerHas()
    {
        installation.MakeResume(Job, null);
        await Refused("can't be read", "get_resume_to_screen", new { job_id = Job });
        var resume = Store.SaveResume(Job, "{}").Id;
        var pdf = new PdfDocumentBuilder();
        pdf.AddPage(PageSize.Letter).AddText("Sam Doe writes C", 12, new(50, 700), pdf.AddStandard14Font(Standard14Font.Helvetica));
        Store.FinishResume(resume, pdf.Build(), 97);
        Store.Rate(Job, 2, Decider.Agent, "Hard to get");

        var waiting = Assert.Single((await Call("list_jobs_needing", new { step = "screen" }))["items"]!.AsArray())!.AsObject();
        Assert.Equal(["company", "id", "title"], waiting.Select(field => field.Key).Order());
        var given = (await Call("get_resume_to_screen", new { job_id = Job })).AsObject();
        Assert.Equal(["company", "description", "job_id", "location", "resume", "resume_id", "title", "url", "workplace"], given.Select(field => field.Key).Order());
        Assert.Equal(("Sam Doe writes C", "Build things"), (((string)given["resume"]!).Trim(), (string?)given["description"]));

        var verdict = new
        {
            job_id = Job, resume_id = resume, verdict = "improve", reasons = new[] { "No Go" }, changes = new[] { "Show Go" },
            requirements = new[] { new { requirement = "Go", shown = "no" } },
        };
        Assert.Equal("improve", (string?)(await Call("save_screening", verdict))["verdict"]);
        Assert.Equal(
            """{"verdict":"improve","reasons":["No Go"],"changes":["Show Go"],"requirements":[{"requirement":"Go","shown":"no","required":true,"line":null}]}""",
            (await Call("list_jobs_needing", new { step = "resume" }))["items"]![0]!["screening"]!.ToJsonString());
        await Refused("no resume that waits", "save_screening", verdict);
    }

    [Fact]
    public async Task AResumeComesAsAFile()
    {
        var content = (await Ask("get_resume_file", new { job_id = Job })).Content;
        Assert.StartsWith("Name: Sam-Doe-Resume-Acme.pdf\nBytes: 13\nSHA-256: ", ((TextContentBlock)content[0]).Text);
        Assert.Equal(Installation.Pdf, ((BlobResourceContents)((EmbeddedResourceBlock)content[1]).Resource).DecodedData.ToArray());
    }

    [Fact]
    public async Task RecordsAreWrittenAsThePortableVersionWritesThem()
    {
        var job = (await Call("get_job", new { job_id = Job })).AsObject();
        Assert.Equal(("Build things", "user", true), ((string?)job["description"], (string?)job["decided_by"], job.ContainsKey("pay_min")));
        Assert.Null(job["pay_min"]);
        Assert.Matches(@"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,6})?Z$", (string?)job["found_at"]);
        Assert.Equal(0, (int?)(await Call("get_stats", new { time_zone = "America/Denver" }))["outcomes"]!["offer"]);
    }

    /// <summary>The fields that the portable version's server gives.</summary>
    [Theory]
    [InlineData("get_job", "application_id", "fit_reason", "source_name")]
    [InlineData("check_resume", "content", "download", "page_fill")]
    [InlineData("list_jobs_needing", "items", "total")]
    [InlineData("get_profile", "anywhere_in_us", "find_companies", "job_titles")]
    [InlineData("list_document_versions", "result")]
    public async Task EachRecordHasItsFields(string tool, params string[] fields)
    {
        object given = tool switch { "list_jobs_needing" => new { step = "rate" }, "list_document_versions" => new { name = "experience" }, _ => new { job_id = Job } };
        var record = (await Call(tool, given)).AsObject();
        Assert.All(fields, field => Assert.True(record.ContainsKey(field), $"{field} isn't in {record.ToJsonString()}"));
    }

    [Fact]
    public async Task SlightlyWrongTypesArePutRight()
    {
        Assert.Equal("Engineer", (string?)(await Call("get_job", new { job_id = $"{Job}" }))["title"]);
        const string jobs = """[{"url": "https://b.com/1", "title": "Nurse", "company": "B", "posted_at": "2026-12-20"}]""";
        Assert.Equal(1, (int?)(await Call("save_jobs", new { jobs }))["added"]);
        Assert.Equal(1, (int?)(await Call("list_jobs", new { limit = 5.0 }))["total"]);
    }

    [Fact]
    public async Task MistakesAreExplained()
    {
        await Refused("job_id is missing", "get_job");
        await Refused("job_id has to be a whole number", "get_job", new { job_id = "x" });
        await Refused("status has to be one of: new, held, accepted, rejected, all", "list_jobs", new { status = "old" });
        await Refused("jobs[0].company is missing", "save_jobs", new { jobs = new[] { new { url = "https://a.com", title = "T" } } });
        await Refused("T: Not a web address: javascript:x", "save_jobs", new { jobs = new[] { new { url = "javascript:x", title = "T", company = "C" } } });
        await Refused("T: \"soon\" isn't a time", "save_jobs", new { jobs = new[] { new { url = "https://a.com", title = "T", company = "C", posted_at = "soon" } } });
        await Refused("changes.years_min has to be at most 60", "save_profile", new { changes = new { years_min = 99 } });
        await Refused("limit has to be at least 1", "list_jobs_needing", new { step = "rate", limit = 0 });
        await Refused("An accepted job needs a rank from 1 to 4", "judge_job", new { job_id = Job, accept = true, reason = "x" });
        await Refused("Only these documents can be changed", "save_document", new { name = "job-fit", text = "x", note = "x" });
        await Assert.ThrowsAsync<McpProtocolException>(() => Ask("approve", null));
    }

    [Fact]
    public async Task OnlyWhatIsGivenChangesInTheProfile()
    {
        var before = Store.Profile();
        await Call("save_profile", new { changes = new { job_titles = new[] { "Dental Hygienist" }, pay_min = 1 } });
        Assert.Equal(before with { JobTitles = ["Dental Hygienist"], PayMin = 1 }, Store.Profile());
    }
}

public sealed class ServerTests : AgentTests
{
    [Theory, InlineData("localhost:8080"), InlineData("127.0.0.1:8080"), InlineData("192.168.1.4"), InlineData("[::1]:8080"), InlineData("pc.local:8080")]
    [InlineData("PC.LAN"), InlineData("scout.example.com:80"), InlineData("localhost.")]
    public void NamesOfThisComputerAndTheHomeNetworkAreAllowed(string host) => Assert.True(new RequestGuard(["scout.example.com"]).Allows(host));

    [Theory, InlineData(""), InlineData("evil.com"), InlineData("evil.com:8080"), InlineData("127.0.0.1.evil.com"), InlineData("local.evil.com")]
    [InlineData("a@localhost"), InlineData(":8080"), InlineData("evil.com/.local"), InlineData("a:b:c")]
    public void OtherNamesAreNot(string host) => Assert.False(new RequestGuard(["scout.example.com"]).Allows(host));

    [Theory, InlineData("POST", null, true), InlineData("POST", "http://localhost:8080", true), InlineData("GET", "https://evil.com", true)]
    [InlineData("POST", "https://evil.com", false), InlineData("POST", "http://localhost:3000", false), InlineData("POST", "null", false), InlineData("POST", "", false)]
    public void OtherWebsitesAreKeptOut(string method, string? origin, bool isAllowed) =>
        Assert.Equal(isAllowed, new RequestGuard().Problem(method, "localhost:8080", origin) is null);

    private static readonly HttpClient client = new();

    private static async Task<(HttpStatusCode Status, string Text, string? Type)> Ask(Server server, string path, object? body = null, string? agent = null, string? origin = null)
    {
        using var request = new HttpRequestMessage(body is null ? HttpMethod.Get : HttpMethod.Post, $"http://127.0.0.1:{server.Port}{path}");
        request.Headers.TryAddWithoutValidation("Accept", "application/json, text/event-stream");
        if (agent is not null) request.Headers.TryAddWithoutValidation("User-Agent", agent);
        if (origin is not null) request.Headers.TryAddWithoutValidation("Origin", origin);
        if (body is not null) request.Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json");
        using var response = await client.SendAsync(request);
        return (response.StatusCode, await response.Content.ReadAsStringAsync(), response.Content.Headers.ContentType?.MediaType);
    }

    private static object Message(string method, object? given = null) => new { jsonrpc = "2.0", id = 1, method, @params = given ?? new { } };

    private static async Task<string> Mcp(Server server, object message, string? agent = null) => (await Ask(server, "/mcp", message, agent)).Text;

    private Task<Server> Start(int port = 0, string? claude = null) => Server.Start(Store, catalog, "1", new(port), _ => { }, claude);

    [Fact]
    public async Task AgentsWithAnyVersionOfTheProtocolCanConnect()
    {
        await using var server = await Start();
        foreach (var version in new[] { "2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25" })
        {
            var hello = Message("initialize", new { protocolVersion = version, capabilities = new { }, clientInfo = new { name = "a", version = "1" } });
            Assert.Contains($"\"protocolVersion\":\"{version}\"", await Mcp(server, hello));
        }
        var call = Message("tools/call", new { name = "get_job", arguments = new { job_id = Job } });
        Assert.Contains("Build things", await Mcp(server, call));
        Assert.Equal(HttpStatusCode.Forbidden, (await Ask(server, "/mcp", call, origin: "https://evil.com")).Status);
        Assert.Contains("start_finder", await Mcp(server, Message("prompts/get", new { name = "cv-set-up" })));
        Assert.Contains("There is no tool with that name", await Mcp(server, Message("tools/call", new { name = "nothing" })));
    }

    [Fact]
    public async Task ClaudeCodeGetsItsSlashCommandsWhenAnAgentConnects()
    {
        var claude = Path.Combine(Store.Folders.Resumes, "claude");
        await using var server = await Start(claude: claude);
        const string claudeCode = "claude-code/2.1.358 (cli)";
        var list = Message("prompts/list");
        Assert.Contains("\"name\":\"cv-find-jobs\"", await Mcp(server, list));
        // It has no folder here yet.
        Assert.Contains("cv-find-jobs", await Mcp(server, list, claudeCode));
        Assert.False(Directory.Exists(claude));

        var own = Path.Combine(claude, "skills", "cv-rate-jobs", "SKILL.md");
        Directory.CreateDirectory(Path.GetDirectoryName(own)!);
        File.WriteAllText(own, "My own");
        // Not every program asks for the prompts.
        await Mcp(server, Message("tools/list"));
        Assert.True(File.Exists(Path.Combine(claude, "skills", "cv-find-jobs", "SKILL.md")));
        // Claude Desktop connects through mcp-remote, which calls itself this.
        Assert.Contains("cv-find-jobs", await Mcp(server, list, "node"));
        Assert.DoesNotContain("cv-find-jobs", await Mcp(server, list, claudeCode));
        Assert.Equal(8, Directory.GetDirectories(Path.Combine(claude, "skills")).Length);
        Assert.Equal("My own", File.ReadAllText(own));
    }

    [Fact]
    public async Task ItGivesOutSkillsAndResumesAndNothingElse()
    {
        await using var server = await Start();
        var skill = await Ask(server, "/api/commands/cv-submit-applications.md");
        Assert.Equal((HttpStatusCode.OK, "text/markdown"), (skill.Status, skill.Type));
        Assert.StartsWith("---\nname: cv-submit-applications\ndescription: \"CV Scout: ", skill.Text);
        Assert.Contains("get_instructions(\"submit-applications\")", skill.Text);
        Assert.DoesNotContain("website", skill.Text);
        Assert.Equal((HttpStatusCode.OK, "%PDF-1.7 test", "application/pdf"), await Ask(server, $"/api/resumes/{Store.ResumeFor(Job)!.File}?download=true"));
        foreach (var path in new[] { "/api/commands/cv-nothing.md", "/api/resumes/..%2Fdata.sqlite", "/api/drafts/approve", "/api/data-file", "/" })
            Assert.Equal(HttpStatusCode.NotFound, (await Ask(server, path)).Status);
    }

    [Fact]
    public async Task AnotherCopyGetsThePortWhenThisOneStops()
    {
        var server = await Start();
        await Assert.ThrowsAsync<IOException>(() => Start(server.Port));
        await server.DisposeAsync();
        await using var next = await Start(server.Port);
        Assert.Equal(server.Port, next.Port);
    }

    [Fact]
    public void OtherComputersGetTheCommandsFromATerminal()
    {
        Assert.Equal(
            """'a','b' | % { $d = "$HOME\.claude\skills\cv-$_"; mkdir $d -Force > $null; irm "http://pc:8080/api/commands/cv-$_.md" -OutFile "$d\SKILL.md" }""",
            CommandSkill.WindowsInstaller(["a", "b"], "http://pc:8080"));
        Assert.Equal(
            """curl -fsS --create-dirs -o "$HOME/.claude/skills/cv-#1/SKILL.md" "http://pc:8080/api/commands/cv-{a,b}.md" """.TrimEnd(),
            CommandSkill.UnixInstaller(["a", "b"], "http://pc:8080"));
    }
}
