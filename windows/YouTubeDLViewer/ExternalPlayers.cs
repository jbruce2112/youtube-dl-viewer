using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32;

namespace YouTubeDLViewer;

/// <summary>One app that can open a video file. <c>Path</c> is null for the app that Windows opens the file with.</summary>
public sealed record ExternalPlayer(string Id, string Title, string? Path)
{
    public const string SystemId = "system";
    public const string VlcId = "vlc";
    public const string CustomId = "custom";

    private static readonly (string Id, string Title, string Exe, string Folder)[] Known =
    [
        (VlcId, "VLC", "vlc.exe", @"VideoLAN\VLC"),
        ("mpc-hc", "MPC-HC", "mpc-hc64.exe", "MPC-HC"),
        ("mpc-be", "MPC-BE", "mpc-be64.exe", "MPC-BE x64"),
        ("mpv", "mpv", "mpv.exe", "mpv"),
        ("wmplayer", "Windows Media Player", "wmplayer.exe", "Windows Media Player"),
    ];

    /// <summary>The installed players, with the default app first and the one that was picked by hand last.</summary>
    public static IReadOnlyList<ExternalPlayer> Options(string? customPath)
    {
        var options = new List<ExternalPlayer> { new(SystemId, "Default app", null) };
        foreach (var (id, title, exe, folder) in Known)
        {
            if (Find(exe, folder) is { } path)
            {
                options.Add(new ExternalPlayer(id, title, path));
            }
        }

        if (customPath != null && File.Exists(customPath))
        {
            options.Add(new ExternalPlayer(CustomId, System.IO.Path.GetFileNameWithoutExtension(customPath), customPath));
        }

        return options;
    }

    public static bool IsVlc(string path) =>
        System.IO.Path.GetFileName(path).Equals("vlc.exe", StringComparison.OrdinalIgnoreCase);

    /// <summary>The program that Windows opens this file with. Null for a Store app, which has no path to start.</summary>
    public static string? DefaultFor(string file)
    {
        var length = 1024u;
        var path = new StringBuilder((int)length);
        const int executable = 2;
        return AssocQueryString(0, executable, System.IO.Path.GetExtension(file), null, path, ref length) == 0
            ? path.ToString()
            : null;
    }

    private static string? Find(string exe, string folder)
    {
        foreach (var root in new[] { Registry.CurrentUser, Registry.LocalMachine })
        {
            using var key = root.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\App Paths\" + exe);
            if (key?.GetValue(null) is string registered && File.Exists(registered.Trim('"')))
            {
                return registered.Trim('"');
            }
        }

        return new[] { Environment.SpecialFolder.ProgramFiles, Environment.SpecialFolder.ProgramFilesX86 }
            .Select(root => System.IO.Path.Combine(Environment.GetFolderPath(root), folder, exe))
            .FirstOrDefault(File.Exists);
    }

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode, EntryPoint = "AssocQueryStringW")]
    private static extern int AssocQueryString(int flags, int what, string association, string? extra, StringBuilder result, ref uint length);
}

/// <summary>A file on this PC, and the place to start it at.</summary>
public sealed record LocalVideo(long Id, string Path, double Resume);

/// <summary>
/// Starts VLC at the saved place and reads how far it got. The Mac app asks VLC with AppleScript. Here VLC answers on
/// an address that only this PC can reach, with a password made for this one start.
/// </summary>
public static class VlcPlayer
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(3) };

    /// <summary>
    /// Returns when VLC closes. <paramref name="sampled"/> is called on the caller's thread, and ends the reading by returning false.
    /// </summary>
    public static async Task Play(string vlc, IReadOnlyList<LocalVideo> videos, Func<long, WatchProgress, bool> sampled)
    {
        var port = FreePort();
        var password = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
        var start = new ProcessStartInfo { FileName = vlc, UseShellExecute = false };
        // With one shared window, a VLC that is already open would take the file and ignore the options here.
        start.ArgumentList.Add("--no-one-instance");
        start.ArgumentList.Add("--extraintf=http");
        start.ArgumentList.Add("--http-host=127.0.0.1");
        start.ArgumentList.Add("--http-port=" + port);
        start.ArgumentList.Add("--http-password=" + password);
        foreach (var video in videos)
        {
            start.ArgumentList.Add(video.Path);
            if (video.Resume >= WatchRules.MinimumProgress)
            {
                // Belongs to the file before it.
                start.ArgumentList.Add(":start-time=" + (int)video.Resume);
            }
        }

        using var process = Process.Start(start);
        if (process == null)
        {
            return;
        }

        var login = new AuthenticationHeaderValue("Basic", Convert.ToBase64String(Encoding.UTF8.GetBytes(":" + password)));
        while (!process.HasExited)
        {
            await Task.Delay(TimeSpan.FromSeconds(2));
            if (await Read(port, login) is not { } status
                || videos.FirstOrDefault(video => SameFile(video.Path, status.Filename)) is not { } playing
                || WatchRules.Record(status.Position, status.Duration) is not { } progress)
            {
                continue;
            }

            if (!sampled(playing.Id, progress))
            {
                return;
            }
        }
    }

    private static bool SameFile(string path, string filename) =>
        Path.GetFileName(path).Equals(filename, StringComparison.OrdinalIgnoreCase);

    private static async Task<VlcStatus?> Read(int port, AuthenticationHeaderValue login)
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, $"http://127.0.0.1:{port}/requests/status.json");
            request.Headers.Authorization = login;
            using var response = await Http.SendAsync(request);
            return response.IsSuccessStatusCode ? VlcStatus.Parse(await response.Content.ReadAsByteArrayAsync()) : null;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            // VLC is still starting, or was just closed.
            return null;
        }
    }

    private static int FreePort()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        listener.Stop();
        return port;
    }
}
