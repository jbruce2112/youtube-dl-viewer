using System.Net;
using System.Runtime.CompilerServices;

namespace YouTubeDLViewer.Tests;

/// <summary>
/// Keeps the tests away from a real index server. Every web request that is not to this computer goes to a proxy
/// that does not exist, so it fails before it leaves.
/// </summary>
internal sealed class TestGuard : IWebProxy
{
    [ModuleInitializer]
    internal static void TurnOn() => HttpClient.DefaultProxy = new TestGuard();

    public ICredentials? Credentials { get; set; }

    public Uri GetProxy(Uri destination) => new("http://127.0.0.1:1");

    public bool IsBypassed(Uri host) => host.IsLoopback;
}

public class TestGuardTests
{
    [Fact]
    public async Task OtherMachinesAreOutOfReach()
    {
        // An address set aside for documentation, so no real machine has it.
        using var http = new HttpClient(new SocketsHttpHandler()) { Timeout = TimeSpan.FromSeconds(20) };
        var error = await Assert.ThrowsAsync<HttpRequestException>(() => http.GetAsync("http://192.0.2.1:8765/v1/health"));
        Assert.Contains("127.0.0.1:1", error.Message);
    }
}
