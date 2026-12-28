using System.Runtime.InteropServices;

namespace CVScout.Desktop;

/// <summary>
/// The app's icon in the corner of the taskbar. It's there because the app goes on without a window, for the finder and for agents.
/// </summary>
internal sealed unsafe class TrayIcon : IDisposable
{
    private const uint Clicked = 0x8001; // WM_APP + 1
    private const uint Add = 0, Change = 1, Delete = 2;
    private const uint HasMessage = 1, HasIcon = 2, HasTip = 4, HasInfo = 0x10;

    /// <summary>Windows calls a plain function, which has to find its way back.</summary>
    private static TrayIcon? current;

    private readonly nint window;
    private readonly nint icon;
    private readonly Action open;
    private readonly (string Name, Action Action)[] menu;

    /// <summary>What Windows sends to every window when its taskbar started again, without the icons.</summary>
    private readonly uint taskbarCreated = Native.RegisterWindowMessage("TaskbarCreated");

    /// <param name="open">What a click does.</param>
    /// <param name="menu">What a right click offers.</param>
    public TrayIcon(nint window, string iconFile, Action open, params (string, Action)[] menu)
    {
        (this.window, this.open, this.menu) = (window, open, menu);
        icon = Native.LoadImage(0, iconFile, 1, 0, 0, 0x10 | 0x40); // IMAGE_ICON, from a file, in the size that the system uses
        current = this;
        Native.SetWindowSubclass(window, &Hear, 1, 0);
        Send(Add, HasMessage | HasIcon | HasTip);
    }

    /// <summary>Says something in the corner of the screen.</summary>
    public void Say(string title, string text) => Send(Change, HasInfo, title, text);

    private void Send(uint message, uint has, string title = "", string text = "")
    {
        var data = new Native.NotifyIconData
        {
            Size = sizeof(Native.NotifyIconData), Window = window, Id = 1, Flags = has, CallbackMessage = Clicked, Icon = icon,
        };
        "CV Scout".CopyTo(new Span<char>(data.Tip, 127));
        title.CopyTo(new Span<char>(data.InfoTitle, 63));
        text.CopyTo(new Span<char>(data.Info, 255));
        Native.NotifyIcon(message, &data);
    }

    [UnmanagedCallersOnly]
    private static nint Hear(nint window, uint message, nint w, nint l, nuint id, nuint data)
    {
        if (current is { } icon)
        {
            if (message == icon.taskbarCreated) icon.Send(Add, HasMessage | HasIcon | HasTip);
            if (message == Clicked)
            {
                const nint LeftUp = 0x0202, RightUp = 0x0205;
                if (l == LeftUp) icon.open();
                if (l == RightUp) icon.ShowMenu();
                return 0;
            }
        }
        return Native.DefSubclassProc(window, message, w, l);
    }

    private void ShowMenu()
    {
        var list = Native.CreatePopupMenu();
        foreach (var (i, item) in menu.Index()) Native.AppendMenu(list, 0, (nuint)i + 1, item.Name);
        Native.GetCursorPos(out var place);
        // Without this, a click elsewhere wouldn't close the menu.
        Native.SetForegroundWindow(window);
        const uint ReturnsChoice = 0x0100, NoMessages = 0x0080, RightButton = 0x0002;
        var chosen = Native.TrackPopupMenuEx(list, ReturnsChoice | NoMessages | RightButton, place.X, place.Y, window, 0);
        Native.DestroyMenu(list);
        if (chosen > 0) menu[chosen - 1].Action();
    }

    public void Dispose()
    {
        Send(Delete, 0);
        current = null;
    }
}
