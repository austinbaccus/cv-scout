namespace CVScout.Desktop;

/// <summary>A question or a form over the window. Escape closes it, unless it's in the middle of something.</summary>
internal abstract partial class Dialog : ContentDialog
{
    protected AppModel App { get; }
    protected Work Work { get; }

    protected Dialog(AppModel app)
    {
        (App, Work) = (app, new(app));
        // Not by itself, because this class isn't the one that Windows' style is for.
        Style = (Style)WindowsApp.Current.Resources["DefaultContentDialogStyle"];
        (Foreground, Background, CornerRadius, RequestedTheme) = (Look.Ink, Look.Page, new(8), app.Theme);
        Closing += (_, closing) => closing.Cancel = Work.IsBusy;
    }

    /// <summary>A title with parts below it.</summary>
    protected void Ask(string title, params ReadOnlySpan<UIElement?> parts)
    {
        this.Named(title);
        var column = Ui.Column(16, [Ui.Heading(title), .. parts]);
        (column.Width, column.Margin) = (520 - 48, new(24));
        Content = column;
    }

    /// <summary>Does something, and closes when it worked.</summary>
    protected async void Finish(Action<Store> work)
    {
        if (await Work.Run(work)) Hide();
    }

    public async Task Open()
    {
        // WinUI can only show one at a time.
        if (App.HasDialog) return;
        App.HasDialog = true;
        try
        {
            XamlRoot = App.Window.Content.XamlRoot;
            await ShowAsync();
        }
        finally
        {
            App.HasDialog = false;
        }
    }
}

/// <summary>Says something, or asks one thing.</summary>
internal sealed partial class Message : Dialog
{
    private bool isYes;

    /// <param name="yes">Without it, there is only something to read.</param>
    private Message(AppModel app, string title, string text, string? yes) : base(app) => Ask(title, Ui.Text(text), Ui.Row(8,
        yes is null ? null : Ui.Button(yes, () => { isYes = true; Hide(); }, Ui.Kind.Primary), Ui.Button(yes is null ? "Close" : "Later", Hide)));

    public static async Task<bool> Show(AppModel app, string title, string text, string? yes = null)
    {
        var message = new Message(app, title, text, yes);
        await message.Open();
        return message.isYes;
    }
}
