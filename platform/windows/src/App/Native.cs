using System.Runtime.InteropServices;

namespace CVScout.Desktop;

/// <summary>What WinUI has no way to ask of Windows.</summary>
internal static unsafe partial class Native
{
    private static uint lastClick;
    private static int lastPlace;

    /// <summary>Whether this click is so soon after the last one, at the same place, that both are one double click.</summary>
    public static bool IsSecondClick()
    {
        var (time, place) = ((uint)Environment.TickCount, GetMessagePos());
        var isSecond = place == lastPlace && time - lastClick < GetDoubleClickTime();
        (lastClick, lastPlace) = (time, place);
        return isSecond;
    }

    /// <summary>Lets another copy of the app come to the front, which only the program in front may do.</summary>
    public static void LetOthersComeForward() => AllowSetForegroundWindow(-1);

    [LibraryImport("user32")]
    private static partial int GetMessagePos();

    [LibraryImport("user32")]
    private static partial uint GetDoubleClickTime();

    [LibraryImport("user32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AllowSetForegroundWindow(int process);

    [LibraryImport("user32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool SetForegroundWindow(nint window);

    [LibraryImport("user32", EntryPoint = "RegisterWindowMessageW", StringMarshalling = StringMarshalling.Utf16)]
    public static partial uint RegisterWindowMessage(string name);

    [LibraryImport("user32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool GetCursorPos(out Place place);

    [LibraryImport("user32")]
    public static partial nint CreatePopupMenu();

    [LibraryImport("user32", EntryPoint = "AppendMenuW", StringMarshalling = StringMarshalling.Utf16)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool AppendMenu(nint menu, uint flags, nuint id, string? text);

    [LibraryImport("user32")]
    public static partial int TrackPopupMenuEx(nint menu, uint flags, int x, int y, nint window, nint area);

    [LibraryImport("user32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool DestroyMenu(nint menu);

    [LibraryImport("user32", EntryPoint = "LoadImageW", StringMarshalling = StringMarshalling.Utf16)]
    public static partial nint LoadImage(nint module, string name, uint type, int width, int height, uint flags);

    [LibraryImport("shell32", EntryPoint = "Shell_NotifyIconW")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool NotifyIcon(uint message, NotifyIconData* data);

    [LibraryImport("comctl32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool SetWindowSubclass(nint window, delegate* unmanaged<nint, uint, nint, nint, nuint, nuint, nint> handler, nuint id, nuint data);

    [LibraryImport("comctl32")]
    public static partial nint DefSubclassProc(nint window, uint message, nint w, nint l);

    [StructLayout(LayoutKind.Sequential)]
    public struct Place
    {
        public int X, Y;
    }

    /// <summary>NOTIFYICONDATAW</summary>
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct NotifyIconData
    {
        public int Size;
        public nint Window;
        public uint Id, Flags, CallbackMessage;
        public nint Icon;
        public fixed char Tip[128];
        public uint State, StateMask;
        public fixed char Info[256];
        public uint Version;
        public fixed char InfoTitle[64];
        public uint InfoFlags;
        public Guid Item;
        public nint BalloonIcon;
    }
}
