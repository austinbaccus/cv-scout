using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.XamlTypeInfo;

namespace CVScout.Desktop;

internal static class Program
{
    // Without STAThread, Windows reads the window for screen readers on another thread, which stops the app.
    [STAThread]
    private static void Main()
    {
        var folders = AppFolders.Current;
        Directory.CreateDirectory(folders.Data);
        var log = new Log(folders.Log);

        // Only one copy of the app can use the data. Windows lets go of the name when the app ends, however it ends.
        var name = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(Path.GetFullPath(folders.Data).ToUpperInvariant())))[..16];
        using var called = new EventWaitHandle(false, EventResetMode.AutoReset, $@"Local\CVScout-{name}-open");
        using var only = new Mutex(true, $@"Local\CVScout-{name}", out var isFirst);
        if (!isFirst)
        {
            log.Write("Another copy uses the data folder, so that one opens");
            Native.LetOthersComeForward();
            called.Set();
            return;
        }
        // The installer waits until nothing has this name.
        using var running = new Mutex(false, "CVScoutIsRunning");

        log.Write($"CV Scout {AppModel.Version} starts");
        AppDomain.CurrentDomain.UnhandledException += (_, end) => log.Write("The app crashed", end.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, lost) => log.Write("Something in the background went wrong", lost.Exception.InnerException);

        WinRT.ComWrappersSupport.InitializeComWrappers();
        WindowsApp.Start(start =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            var app = new App(folders, log, called);
        });
    }
}

/// <summary>The app has no XAML files, so it says itself where WinUI finds the types of its own controls.</summary>
internal sealed partial class App : WindowsApp, IXamlMetadataProvider
{
    private readonly XamlControlsXamlMetaDataProvider types = new();
    private readonly AppFolders folders;
    private readonly Log log;
    private readonly EventWaitHandle called;
    private MainWindow? window;

    public App(AppFolders folders, Log log, EventWaitHandle called)
    {
        (this.folders, this.log, this.called) = (folders, log, called);
        UnhandledException += (_, problem) =>
        {
            // A page that fails shouldn't stop the finder and the agents. The places in the code say nothing about the user.
            log.Write($"Something in the window went wrong{Environment.NewLine}{problem.Exception.StackTrace}", problem.Exception);
            problem.Handled = true;
        };
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        Resources.MergedDictionaries.Add(new XamlControlsResources());
        Look.AddTo(Resources);
        window = new(folders, log);
        window.Open();
        ThreadPool.RegisterWaitForSingleObject(called, (_, _) => window.DispatcherQueue.TryEnqueue(window.Open), null, Timeout.Infinite, executeOnlyOnce: false);
    }

    public IXamlType GetXamlType(Type type) => types.GetXamlType(type);
    public IXamlType GetXamlType(string fullName) => types.GetXamlType(fullName);
    public XmlnsDefinition[] GetXmlnsDefinitions() => types.GetXmlnsDefinitions();
}
