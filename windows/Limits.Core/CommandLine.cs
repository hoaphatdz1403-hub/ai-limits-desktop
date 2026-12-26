using System.ComponentModel;
using System.Diagnostics;
using System.Text;
using System.Text.RegularExpressions;

namespace Limits.Core;

public sealed record UsageCommand(string Tool, string[] Arguments, Version? Minimum = null)
{
    public static UsageCommand For(Account a) => a.Connection.Kind switch
    {
        Method.Codex => new("codex", ["-s", "read-only", "-a", "never", "app-server"]),
        Method.Grok => new("grok", ["usage", "--json"], new Version(2, 0)),
        Method.Antigravity => new("agy", ["usage", "--json"], new Version(1, 5, 22)),
        Method.Muse => new("muse", ["usage", "--json"]),
        Method.Qwen => new("qwencloud", ["subscription","tokenplan","status","--edition","individual","--format","json"]),
        Method.Bailian => new("bl", ["usage", a.ServiceId == "alibaba-coding-plan" ? "coding-plan" : "token-plan", "--output", "json"]),
        _ => throw LimitsException.Invalid()
    };

    public bool Supported(string output)
    {
        if (Tool == "muse") return output.Contains("usage", StringComparison.OrdinalIgnoreCase);
        if (Minimum == null) return true;
        var match = Regex.Match(output, @"\b\d{1,6}\.\d{1,6}(?:\.\d{1,6})?", RegexOptions.CultureInvariant, TimeSpan.FromSeconds(1));
        return match.Success && Version.TryParse(match.Value, out var v) && v >= Minimum;
    }
}

public static class CommandLine
{
    public static async Task<Snapshot> Fetch(Account a, CancellationToken cancel)
    {
        var cmd = UsageCommand.For(a);
        var path = Locate(cmd.Tool) ?? throw new LimitsException($"Не найден {cmd.Tool}. Установите его и добавьте в PATH, затем перезапустите «Лимиты».");
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timeout.CancelAfter(TimeSpan.FromSeconds(35));
        try
        {
            if (cmd.Minimum != null || a.Kind == Method.Muse)
            {
                var info = await Run(path, [a.Kind == Method.Muse ? "--help" : "--version"], a.Kind, false, timeout.Token);
                if (!cmd.Supported(info)) throw new LimitsException($"Обновите {cmd.Tool}. " + a.Service.Help);
            }
            var text = await Run(path, cmd.Arguments, a.Kind, a.Kind == Method.Codex, timeout.Token);
            return Parse(a, J.Parse(text), DateTimeOffset.UtcNow);
        }
        catch (Exception e) when (e is IOException or Win32Exception or UnauthorizedAccessException)
        {
            throw new LimitsException($"Не удалось запустить {cmd.Tool}. Проверьте установку и вход в сервис.");
        }
    }

    public static Snapshot Parse(Account a, J json, DateTimeOffset now) => a.Connection.Kind switch
    {
        Method.Codex when json["id"].Number != 2 || json["error"].Exists => throw new LimitsException("Проверьте вход в Codex по подписке ChatGPT."),
        Method.Codex => Readings.ChatGpt(json["result"], false, now),
        Method.Grok => Readings.Grok(json),
        Method.Antigravity => Readings.Antigravity(json),
        Method.Muse => Readings.Muse(json, false),
        Method.Qwen => Readings.Qwen(json),
        Method.Bailian => Readings.Alibaba(json, a.ServiceId == "alibaba-coding-plan", false),
        _ => throw LimitsException.Invalid()
    };

    // Never search the current working directory or open command files supplied by a service.
    private static string? Locate(string tool)
    {
        var dirs = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator)
            .Append(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "npm"))
            .Append(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin"));
        foreach (var part in dirs)
        {
            var dir = part.Trim().Trim('"');
            if (!Path.IsPathFullyQualified(dir) || dir.StartsWith(@"\\", StringComparison.Ordinal)) continue;
            foreach (var ext in new[] { ".exe", ".cmd" })
            {
                var file = Path.Combine(dir, tool + ext);
                if (ext == ".cmd" && file.IndexOfAny(['"', '%', '!', '^', '&', '|', '<', '>', '\r', '\n']) >= 0) continue;
                if (File.Exists(file)) return file;
            }
        }
        return null;
    }

    private static async Task<string> Run(string path, string[] args, Method method, bool rpc, CancellationToken token)
    {
        var start = new ProcessStartInfo(path)
        {
            WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            RedirectStandardInput = true, RedirectStandardError = true, RedirectStandardOutput = true,
            StandardOutputEncoding = new UTF8Encoding(false), StandardInputEncoding = new UTF8Encoding(false),
            UseShellExecute = false, CreateNoWindow = true
        };
        if (path.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase))
        {
            // npm creates .cmd launchers. Arguments are fixed literals from UsageCommand.For only.
            start.FileName = Path.Combine(Environment.SystemDirectory, "cmd.exe");
            start.Arguments = "/d /v:off /s /c \"\"" + path + "\" " + string.Join(' ', args) + "\"";
        }
        else foreach (var arg in args) start.ArgumentList.Add(arg);
        // Avoid changing a subscription login into API mode through inherited credentials.
        foreach (var name in start.Environment.Keys.ToArray())
            if (name.EndsWith("_API_KEY", StringComparison.OrdinalIgnoreCase) || name.EndsWith("_TOKEN", StringComparison.OrdinalIgnoreCase)
                || name.EndsWith("_SECRET", StringComparison.OrdinalIgnoreCase) || name.EndsWith("_PASSWORD", StringComparison.OrdinalIgnoreCase))
                start.Environment.Remove(name);
        start.Environment["NO_COLOR"] = "1";
        if (method == Method.Antigravity) start.Environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true";
        if (method == Method.Muse)
        {
            start.Environment["MUSE_NO_AUTO_UPDATE"] = "1";
            start.Environment["MUSE_LOGIN"] = "0";
        }
        token.ThrowIfCancellationRequested();
        using var proc = Process.Start(start) ?? throw new LimitsException("Ошибка запуска программы.");
        using var closing = CancellationTokenSource.CreateLinkedTokenSource(token);
        var errors = proc.StandardError.BaseStream.CopyToAsync(Stream.Null, closing.Token);
        try
        {
            if (rpc)
            {
                await proc.StandardInput.WriteLineAsync("""{"id":1,"method":"initialize","params":{"clientInfo":{"name":"ai-limits","title":"AI Limits","version":"1.1"}}}""");
                await Reply(proc.StandardOutput, 1, token);
                await proc.StandardInput.WriteLineAsync("""{"method":"initialized","params":{}}""");
                await proc.StandardInput.WriteLineAsync("""{"id":2,"method":"account/rateLimits/read"}""");
                return await Reply(proc.StandardOutput, 2, token);
            }
            proc.StandardInput.Close();
            var text = await ReadBounded(proc.StandardOutput, token);
            await proc.WaitForExitAsync(token);
            if (proc.ExitCode != 0) throw new LimitsException("Программа не вернула данные. Проверьте вход и версию CLI.");
            return text;
        }
        finally
        {
            closing.Cancel();
            try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); }
            catch (Exception e) when (e is InvalidOperationException or Win32Exception) { }
            try { await errors.WaitAsync(TimeSpan.FromSeconds(2), CancellationToken.None); }
            catch (Exception e) when (e is OperationCanceledException or IOException or TimeoutException) { }
        }
    }

    public static async Task<string> ReadBounded(TextReader reader, CancellationToken token)
    {
        var buffer = new char[8192];
        var text = new StringBuilder();
        while (true)
        {
            var count = await reader.ReadAsync(buffer.AsMemory(), token);
            if (count == 0) return text.ToString().TrimStart('\uFEFF');
            if (text.Length + count > 4_194_304) throw LimitsException.Invalid();
            text.Append(buffer, 0, count);
        }
    }

    public static async Task<string> Reply(TextReader reader, int expected, CancellationToken token)
    {
        for (int i = 0; i < 256; ++i)
        {
            var line = await reader.ReadLineAsync(token);
            if (line == null || line.Length > 4_194_304) break;
            J message;
            try { message = J.Parse(line); } catch (LimitsException) { continue; }
            if (message["id"].Number == expected && (message["result"].Exists || message["error"].Exists)) return line;
        }
        throw new LimitsException("Codex не ответил. Проверьте вход и обновите Codex CLI.");
    }
}
