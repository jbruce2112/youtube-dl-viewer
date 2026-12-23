using Windows.Security.Credentials;

namespace YouTubeDLViewer;

/// <summary>
/// The xAI key and the SMB password stay in Credential Manager.
/// A blank password on save keeps the one already stored. Clear removes the password.
/// </summary>
public static class SecretStore
{
    private const string ApiResource = "YouTubeDLViewer.xai";
    private const string SmbResource = "YouTubeDLViewer.smb";

    public static string? ApiKey()
    {
        var fromEnvironment = Environment.GetEnvironmentVariable("XAI_API_KEY")?.Trim();
        if (!string.IsNullOrEmpty(fromEnvironment))
        {
            return fromEnvironment;
        }

        return Read(ApiResource, "default");
    }

    public static bool ApiKeyIsEnvironment =>
        !string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("XAI_API_KEY"));

    public static void SaveApiKey(string key)
    {
        var trimmed = key.Trim();
        if (trimmed.Length == 0)
        {
            return;
        }

        Write(ApiResource, "default", trimmed);
    }

    public static void RemoveApiKey() => Delete(ApiResource, "default");

    public static string? SmbPassword(string username) => Read(SmbResource, username.Trim());

    /// <summary>Stores a new password. A blank password leaves the saved one in place.</summary>
    public static void SaveSmbPassword(string username, string? password)
    {
        var user = username.Trim();
        if (user.Length == 0 || string.IsNullOrEmpty(password))
        {
            return;
        }

        Write(SmbResource, user, password);
    }

    public static void ClearSmb(string? username)
    {
        if (!string.IsNullOrWhiteSpace(username))
        {
            Delete(SmbResource, username.Trim());
        }
    }

    private static void Write(string resource, string user, string secret)
    {
        Delete(resource, user);
        new PasswordVault().Add(new PasswordCredential(resource, user, secret));
    }

    private static string? Read(string resource, string user)
    {
        if (user.Length == 0)
        {
            return null;
        }

        try
        {
            var credential = new PasswordVault().Retrieve(resource, user);
            credential.RetrievePassword();
            var password = credential.Password?.Trim();
            return string.IsNullOrEmpty(password) ? null : password;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static void Delete(string resource, string user)
    {
        try
        {
            var vault = new PasswordVault();
            vault.Remove(vault.Retrieve(resource, user));
        }
        catch (Exception)
        {
            // Already absent.
        }
    }
}
