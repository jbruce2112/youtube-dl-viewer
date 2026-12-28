using Windows.Security.Credentials;

namespace YouTubeDLViewer;

/// <summary>Earlier versions kept a share password in Credential Manager. Videos now come from the index server.</summary>
public static class SecretStore
{
    private const string SmbResource = "YouTubeDLViewer.smb";

    public static void ClearSmb(string username)
    {
        try
        {
            var vault = new PasswordVault();
            vault.Remove(vault.Retrieve(SmbResource, username.Trim()));
        }
        catch (Exception)
        {
            // Already absent.
        }
    }
}
