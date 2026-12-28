using System.Diagnostics;
using System.Runtime.InteropServices;

namespace YouTubeDLViewer;

internal static class ShellActions
{
    public static void Reveal(string path)
    {
        Process.Start(new ProcessStartInfo
        {
            FileName = "explorer.exe",
            Arguments = "/select,\"" + path + "\"",
            UseShellExecute = true,
        });
    }

    public static void OpenDefault(string path)
    {
        Process.Start(new ProcessStartInfo
        {
            FileName = path,
            UseShellExecute = true,
        });
    }

    public static void OpenWith(IntPtr window, string path)
    {
        var info = new OpenAsInfo
        {
            File = path,
            Flags = 0x4,
        };
        _ = SHOpenWithDialog(window, ref info);
    }

    public static void OpenLink(string url)
    {
        Process.Start(new ProcessStartInfo
        {
            FileName = url,
            UseShellExecute = true,
        });
    }

    public static void CopyText(string text)
    {
        var package = new Windows.ApplicationModel.DataTransfer.DataPackage();
        package.SetText(text);
        Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(package);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct OpenAsInfo
    {
        public string File;
        public string? Class;
        public int Flags;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "SHOpenWithDialog")]
    private static extern int SHOpenWithDialog(IntPtr owner, ref OpenAsInfo info);
}
