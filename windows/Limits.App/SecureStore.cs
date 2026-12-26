using Microsoft.Win32;
using System.Security.Cryptography;
using System.Text.Json;

namespace Limits.App;

// Only ciphertext reaches the file system, including the intermediate file used by atomic updates.
internal sealed class SecureStore(string root)
{
    internal static string Location => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AI Limits");
    internal string Profile(Guid id) => Path.Combine(root, "Web", id.ToString("N"));
    private string FileName(string name) => Path.Combine(root, name + ".dpapi");
    internal Preferences Load()
    {
        var settings = Read<Preferences>("accounts") ?? new Preferences();
        if (settings.Accounts == null || settings.Accounts.Any(a => a == null || a.Id == Guid.Empty || a.Label == null ||
            a.Label.Length > 80 || a.Connection.Kind != a.Kind || (a.Last != null && (a.Last.Limits == null || a.Last.Amounts == null))) ||
            settings.Accounts.DistinctBy(a => a.Id).Count() != settings.Accounts.Count ||
            settings.Accounts.Where(a => a.Kind == Method.Web).GroupBy(a => a.ProfileId)
                .Any(g => g.Key == Guid.Empty || g.Count() > 1)) throw LimitsException.Invalid();
        if (settings.Interval is not (2 or 5 or 15 or 30 or 60)) settings.Interval = 5;
        if (settings.Pinned != null && !settings.Accounts.Any(a => a.Id == settings.Pinned)) settings.Pinned = null;
        return settings;
    }
    internal void Save(Preferences settings) => Write("accounts", settings);
    internal Snapshot ReadStatus() => Read<Snapshot>("status")?.Checked() ??
        throw new LimitsException("Жду передачи лимитов через строку состояния Claude Code.");
    internal void WriteStatus(Snapshot snapshot) => Write("status", snapshot);
    internal void RemoveStatus() => File.Delete(FileName("status"));
    internal async Task<bool> RemoveProfile(Guid id)
    {
        var path = Profile(id);
        for (int i = 0; i < 8; i++)
        {
            try
            {
                if (Directory.Exists(path)) Directory.Delete(path, true);
                return true;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { await Task.Delay(300); }
        }
        return false;
    }
    private T? Read<T>(string key) where T : class
    {
        var path = FileName(key);
        byte[] data;
        try
        {
            if (new FileInfo(path).Length > 16_777_216) throw LimitsException.Invalid();
            data = File.ReadAllBytes(path);
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return null; }
        var plain = ProtectedData.Unprotect(data, null, DataProtectionScope.CurrentUser);
        try { return JsonSerializer.Deserialize<T>(plain) ?? throw LimitsException.Invalid(); }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }
    private void Write<T>(string key, T value)
    {
        var path = FileName(key);
        Directory.CreateDirectory(root);
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        var bytes = JsonSerializer.SerializeToUtf8Bytes(value);
        try
        {
            var protectedData = ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser);
            if (protectedData.Length > 16_777_216) throw LimitsException.Invalid();
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.Write(protectedData);
                stream.Flush(true);
            }
            File.Move(temp, path, true);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
            if (File.Exists(temp)) File.Delete(temp);
        }
    }
}

internal static class LoginItem
{
    private const string Run = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string Name = "AI Limits";
    private static string Command => "\"" + (Environment.ProcessPath ?? throw LimitsException.Invalid()) + "\" --background";
    internal static bool Enabled
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(Run);
            return string.Equals(key?.GetValue(Name) as string, Command, StringComparison.OrdinalIgnoreCase);
        }
        set
        {
            using var key = Registry.CurrentUser.CreateSubKey(Run, true);
            if (value) key.SetValue(Name, Command, RegistryValueKind.String);
            else key.DeleteValue(Name, false);
            if (Enabled != value) throw new LimitsException("Проверьте доступ к автозагрузке Windows.");
        }
    }
}
