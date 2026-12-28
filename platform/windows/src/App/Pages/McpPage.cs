using CVScout.AgentServer;

namespace CVScout.Desktop;

/// <summary>How to connect an agent, and what to tell it.</summary>
internal sealed partial class McpPage : Grid
{
    /// <summary>What a new user pastes into their agent.</summary>
    public static readonly string SetUpPrompt = Prompt("set-up");

    private static string Prompt(string command) => $"""Call get_instructions("{command}") on the cv-scout MCP server and follow what it returns.""";

    private readonly AppModel app;
    private readonly TextBlock setUp = Ui.Text("");
    private readonly ProblemBox serverProblem = new();

    public McpPage(AppModel app)
    {
        this.app = app;
        var page = Ui.Column(24, serverProblem).Inset(24);
        page.MaxWidth = 1440;
        Children.Add(Ui.Scrolling(page));

        void ShowServer() => serverProblem.Show(app.Steps.Server.Problem);
        void Changed() => app.InWindow(ShowServer);
        Loaded += (_, _) => { app.Steps.ServerChanged += Changed; ShowServer(); };
        Unloaded += (_, _) => app.Steps.ServerChanged -= Changed;

        _ = new Live<bool>(this, app, () => db => app.Store.MissingDocuments(db).Count == 0, isDone => setUp.Text = isDone
            ? "You’ve done this. Paste it into your agent again to change your experience, form answers or the jobs you want."
            : "Do this once you’re connected. Have your resumes ready, all of them. Paste this into your agent, and it asks about your experience, your answers for application forms, and the jobs you want.");
        Fill(page);
    }

    private async void Fill(StackPanel page)
    {
        var reading = new Work(app);
        if (await reading.Run(store => (Commands: store.Instructions(), Tools: AgentServer.AgentServer.Tools(app.Folders.Catalog))) is not (true, var (commands, tools)))
        {
            page.Children.Add(reading.Problem);
            return;
        }
        var settings = app.Settings;
        page.Children.Add(Part("Server address", new Copyable(settings.Address, "address"), Ui.Note(settings.IsOpenToNetwork
            ? "Works from any computer on your network. The setup below already uses this address."
            : "This address only works on this computer. To connect from another one, allow it in the settings first.")));

        var steps = Ui.Column(16);
        var harnesses = Harness.All(settings, commands.Select(command => command.Name));
        void Show(Harness harness)
        {
            steps.Children.Clear();
            foreach (var (i, step) in harness.Steps.Index()) steps.Children.Add(Numbered(i + 1, step.Text, step.Code, step.Label));
            steps.Children.Add(Ui.Banner(harness.Note));
            if (harness.Guide is { } guide) steps.Children.Add(Ui.Outside("Official guide", guide).To(HorizontalAlignment.Left));
        }
        Show(harnesses[0]);
        page.Children.Add(Part("Connect", new Tabs<Harness>("Which harness", harnesses[0], harnesses.Select(harness => (harness, harness.Name)), Show), steps));

        page.Children.Add(new EmailPanel(app));
        page.Children.Add(Part("Set up", setUp, new Copyable(SetUpPrompt, "set-up prompt")));

        var run = Ui.Column(16);
        foreach (var (i, command) in commands.Where(command => command.Name != "set-up").Index())
            run.Children.Add(Numbered(i + 1, command.Description, Prompt(command.Name), $"prompt for {command.Name}"));
        page.Children.Add(Part("Run a step",
            Ui.Text("Paste one of these into any harness you connected, or use it as the prompt of a scheduled task. The instructions come from this server."), run,
            Ui.Note("Run them in this order. A step with nothing to do just ends. Schedule them on a computer in your network that stays awake, because cloud agents can’t reach this server. Run each one by hand first and allow the tools it asks for, or later runs will stall.")));
        page.Children.Add(Part("Try it", new Copyable("Use cv-scout to show my job search stats and the three best jobs to apply to.", "prompt")));

        var list = Ui.Column(16);
        foreach (var tool in tools) list.Children.Add(Ui.Column(4, Ui.Text(tool.Name, isBold: true).Selectable(), Ui.Note(tool.Text).Selectable()));
        page.Children.Add(Part("What agents can do here", Ui.Note("Agents can only send applications you approved under Applications, “To send”."), list));
    }

    private static Border Part(string title, params ReadOnlySpan<UIElement?> parts) => Ui.Panel(Ui.Column(16, [Ui.Heading(title), .. parts]));

    private static Grid Numbered(int number, string text, string? code, string label) =>
        Ui.Across(12, ("auto", Ui.Text($"{number}.", Look.BrandInk)), ("*", Ui.Column(10, Ui.Text(text), code is null ? null : new Copyable(code, label))));
}
