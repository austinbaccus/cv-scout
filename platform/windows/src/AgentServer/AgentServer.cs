using System.Net;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using ModelContextProtocol;
using ModelContextProtocol.Protocol;

namespace CVScout.AgentServer;

/// <param name="Port">0 picks a free one.</param>
/// <param name="IsOpenToNetwork">Whether other computers on the network can connect, or only this one. There is no password.</param>
public sealed record ServerSettings(int Port = 8080, bool IsOpenToNetwork = false)
{
    /// <summary>Extra names that the server may be reached under.</summary>
    public Items<string> AllowedHosts { get; init; } = [];
}

/// <param name="Text">What agents are told about it.</param>
public sealed record ToolDescription(string Name, string Text);

/// <summary>Lets agents reach the jobs, sources, applications, resumes and documents, over MCP at <c>/mcp</c>.</summary>
public sealed class AgentServer : IAsyncDisposable
{
    private readonly WebApplication web;

    private AgentServer(WebApplication web, int port) => (this.web, Port) = (web, port);

    /// <summary>The port it listens on.</summary>
    public int Port { get; }

    /// <summary>What agents can do.</summary>
    /// <param name="catalog"><c>shared/mcp.json</c>.</param>
    public static Items<ToolDescription> Tools(string catalog) =>
        new Catalog(catalog).Tools.Select(tool => new ToolDescription(tool.Name, tool.Description ?? "")).ToItems();

    /// <summary>Starts it. It throws an IOException if another program uses the port.</summary>
    /// <param name="catalog"><c>shared/mcp.json</c>.</param>
    /// <param name="report">Gets what went wrong inside the server, without anything about the user or their jobs.</param>
    /// <param name="claude">
    /// Claude Code's own folder, to add the slash commands to when an agent connects from this computer. Without it, they aren't.
    /// </param>
    public static async Task<AgentServer> Start(
        Store store, string catalog, string version, ServerSettings settings, Action<string> report, string? claude = null)
    {
        var tools = new Tools(store, new(catalog), claude is null ? null : new EmailGuard(store, claude));
        // Nothing around the app, such as a settings file or an environment variable, changes this server.
        var builder = WebApplication.CreateEmptyBuilder(new() { ApplicationName = "CV Scout", ContentRootPath = AppContext.BaseDirectory });
        builder.WebHost.UseKestrelCore().ConfigureKestrel(options =>
        {
            options.AddServerHeader = false;
            // 100 postings with their descriptions stay far below this.
            options.Limits.MaxRequestBodySize = 32 << 20;
            options.Listen(settings.IsOpenToNetwork ? IPAddress.Any : IPAddress.Loopback, settings.Port);
        });
        builder.Services.AddRoutingCore().AddHttpContextAccessor();
        AddMcp(builder.Services, tools, version, report, claude);

        var web = builder.Build();
        var guard = new RequestGuard(settings.AllowedHosts);
        web.Use((context, next) => guard.Problem(context.Request.Method, context.Request.Host.Value ?? "", context.Request.Headers.Origin) is { } problem
            ? WebPages.Detail(problem, StatusCodes.Status403Forbidden).ExecuteAsync(context) : next(context));
        web.MapMcp("/mcp");
        WebPages.Map(web, store);
        try
        {
            await web.StartAsync().ConfigureAwait(false);
        }
        catch
        {
            await web.DisposeAsync().ConfigureAwait(false);
            throw;
        }
        var addresses = web.Services.GetRequiredService<IServer>().Features.Get<IServerAddressesFeature>()!.Addresses;
        return new(web, BindingAddress.Parse(addresses.Single()).Port);
    }

    private static void AddMcp(IServiceCollection services, Tools tools, string version, Action<string> report, string? claude)
    {
        static HttpContext Request(IServiceProvider? services) => services!.GetRequiredService<IHttpContextAccessor>().HttpContext!;

        static bool IsHere(HttpContext request) => Equals(request.Connection.RemoteIpAddress, request.Connection.LocalIpAddress);

        // Agents ask for the tools and prompts when they connect, so that is when Claude Code on this computer gets its slash commands.
        // Claude Desktop connects through mcp-remote, which doesn't say who it's for, so they are added whichever agent asks.
        bool AddCommands(HttpContext request)
        {
            if (claude is null || !IsHere(request)) return false;
            try
            {
                return CommandSkill.Add(tools.Store.Instructions(), tools.Store.BlockedEmailTools(), claude);
            }
            catch (Exception error)
            {
                report($"The slash commands couldn't be added to Claude Code: {error.GetType().Name}");
                return false;
            }
        }

        services.AddMcpServer(options =>
            {
                options.ServerInfo = new() { Name = "cv-scout", Version = version };
                options.ServerInstructions = tools.Catalog.Instructions;
            })
            .WithHttpTransport(options => options.Stateless = true)
            .WithListToolsHandler((request, _) =>
            {
                AddCommands(Request(request.Services));
                return new(new ListToolsResult { Tools = [.. tools.Catalog.Tools] });
            })
            .WithCallToolHandler(async (request, _) =>
            {
                static CallToolResult Failed(string problem) => new() { IsError = true, Content = [new TextContentBlock { Text = problem }] };
                try
                {
                    var context = Request(request.Services);
                    return await tools.Call(request.Params.Name, request.Params.Arguments, context.Request.Host.Value!, IsHere(context)).ConfigureAwait(false);
                }
                catch (Problem problem)
                {
                    return Failed(problem.Message);
                }
                catch (Exception error) when (error is not McpException)
                {
                    report($"The tool {request.Params.Name} failed: {error.GetType().Name}");
                    return Failed("CV Scout couldn't do this. Its log says more");
                }
            })
            // The same commands for harnesses that show a server's prompts in a menu. Not all do, so get_instructions is the way that always
            // works.
            .WithListPromptsHandler((request, _) =>
            {
                var context = Request(request.Services);
                // Claude Code would list them as /mcp__cv-scout__cv-find-jobs, next to /cv-find-jobs.
                var isClaudeCode = context.Request.Headers.UserAgent.ToString().StartsWith("claude-code/", StringComparison.Ordinal);
                if (AddCommands(context) && isClaudeCode) return new(new ListPromptsResult());
                return new(new ListPromptsResult
                {
                    Prompts = [.. tools.Store.Instructions().Select(command => new Prompt { Name = Instructions.Prefix + command.Name, Description = command.Description })],
                });
            })
            .WithGetPromptHandler((request, _) =>
            {
                try
                {
                    var command = tools.Store.Instructions(request.Params.Name);
                    var message = new PromptMessage { Role = Role.User, Content = new TextContentBlock { Text = tools.Instructions(command.Name, IsHere(Request(request.Services))) } };
                    return new(new GetPromptResult { Description = command.Description, Messages = [message] });
                }
                catch (Problem problem)
                {
                    throw new McpProtocolException(problem.Message, McpErrorCode.InvalidParams);
                }
            });
    }

    /// <summary>Stops listening, and gives requests that are being answered a moment.</summary>
    public async ValueTask DisposeAsync()
    {
        using var patience = new CancellationTokenSource(TimeSpan.FromSeconds(2));
        await web.StopAsync(patience.Token).ConfigureAwait(false);
        await web.DisposeAsync().ConfigureAwait(false);
    }
}
