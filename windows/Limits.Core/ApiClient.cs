using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Text;

namespace Limits.Core;

public sealed class ApiClient : IDisposable
{
    private readonly HttpClient http;
    public ApiClient(HttpMessageHandler? handler = null)
    {
        http = new HttpClient(handler ?? new HttpClientHandler
        {
            AllowAutoRedirect = false, UseCookies = false, AutomaticDecompression = DecompressionMethods.All
        }) { Timeout = TimeSpan.FromSeconds(25), MaxResponseContentBufferSize = 4_194_304 };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("AI-Limits/1.1 (Windows)");
        http.DefaultRequestHeaders.Accept.ParseAdd("application/json");
    }
    public void Dispose() => http.Dispose();

    public async Task<Snapshot> Fetch(Account account, DateTimeOffset now, CancellationToken cancel,
        Func<string>? readHermes = null)
    {
        var method = account.Connection.Kind;
        var id = account.ServiceId;
        var key = method switch
        {
            Method.Hermes => (readHermes ?? (() => Hermes.Read(now)))(),
            Method.Api => account.Key?.Trim(),
            _ => throw LimitsException.Invalid()
        };
        if (string.IsNullOrWhiteSpace(key) || key.Length > 16384 || key.Any(ch => ch is < '!' or > '~')) throw LimitsException.Login();
        var china = account.Variant == "china";
        async Task<J> Get(string address, bool optional = false)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, address);
            switch (id)
            {
                case "elevenlabs": request.Headers.Add("xi-api-key", key); break;
                case "claude-api":
                    request.Headers.Add("x-api-key", key);
                    request.Headers.Add("anthropic-version", "2026-10-21");
                    request.Headers.Add("anthropic-beta", "analytics-usage-cost-2026-08-24");
                    break;
                default: request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key); break;
            }
            using var response = await http.SendAsync(request, cancel).ConfigureAwait(false);
            if (response.StatusCode is HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden)
            {
                if (optional) return default;
                if (id == "elevenlabs")
                {
                    var body = await response.Content.ReadAsStringAsync(cancel).ConfigureAwait(false);
                    if (body.Contains("permission", StringComparison.OrdinalIgnoreCase) ||
                        body.Contains("user_read", StringComparison.OrdinalIgnoreCase))
                        throw new LimitsException("Разрешите ключу ElevenLabs доступ User → Access.");
                }
                if (response.StatusCode == HttpStatusCode.Forbidden)
                    throw new LimitsException("Недостаточно прав. " + account.Service.Help);
                throw LimitsException.Login();
            }
            if ((int)response.StatusCode == 429)
            {
                var retry = response.Headers.RetryAfter;
                var wait = retry?.Delta ?? (retry?.Date - now) ?? TimeSpan.FromMinutes(5);
                throw new LimitsException("Слишком много запросов. Повторю позже.",
                    TimeSpan.FromSeconds(Math.Clamp(wait.TotalSeconds, 30, 86400)));
            }
            if (response.StatusCode == HttpStatusCode.NotFound && id == "kimi")
                throw new LimitsException("Проверьте регион и ключ Kimi Code.");
            if (!response.IsSuccessStatusCode) throw new LimitsException($"Не удалось получить данные (HTTP {(int)response.StatusCode}).");
            return J.Parse(await response.Content.ReadAsStringAsync(cancel).ConfigureAwait(false));
        }

        try
        {
            switch (id)
            {
                case "deepseek": return Readings.DeepSeek(await Get("https://api.deepseek.com/user/balance"));
                case "openrouter": return Readings.OpenRouter((await Get("https://openrouter.ai/api/v1/key"))["data"],
                    (await Get("https://openrouter.ai/api/v1/credits", true))["data"], now);
                case "elevenlabs": return Readings.ElevenLabs(await Get("https://api.elevenlabs.io/v1/user/subscription"));
                case "moonshot-api":
                    return Readings.Moonshot((await Get(china ? "https://api.moonshot.cn/v1/users/me/balance"
                        : "https://api.moonshot.ai/v1/users/me/balance"))["data"], china ? "CNY" : "USD");
                case "opencode-go": return Readings.OpenCode(await Get("https://opencode.ai/inference/go/v1/usage"));
                case "kimi": return Readings.Kimi(await Get(china ? "https://api.kimi.com/coding/v1/usages" : "https://api.kimi.ai/coding/v1/usages"));
                case "nous": return Readings.Nous(await Get("https://portal.nousresearch.com/api/oauth/account"));
                case "xai-api":
                    var about = await Get("https://management-api.x.ai/auth/management-keys/validation");
                    var team = about[about["scope"].Text == "SCOPE_TEAM" ? "scopeId" : "teamId"].Text;
                    if (team is not { Length: <= 128 } || !team.All(c => char.IsAsciiLetterOrDigit(c) || c == '-'))
                        throw new LimitsException("Нужен ключ управления отдельной командой xAI.");
                    var billing = "https://management-api.x.ai/v1/billing/teams/" + team;
                    var balance = await Get(billing + "/prepaid/balance");
                    J preview = default;
                    try { preview = await Get(billing + "/postpaid/invoice/preview", true); }
                    catch (LimitsException e) when (e.Retry == null) { }
                    catch (HttpRequestException) { }
                    return Readings.Xai(balance, preview);
                case "openai-api":
                case "claude-api": return await Costs(id == "openai-api", now, url => Get(url));
                default: throw LimitsException.Invalid();
            }
        }
        catch (OverflowException) { throw LimitsException.Invalid(); }
        catch (HttpRequestException) { throw new LimitsException("Не удалось связаться с сервисом. Проверьте подключение к сети."); }
    }

    private static async Task<Snapshot> Costs(bool openAI, DateTimeOffset now, Func<string, Task<J>> get)
    {
        var utc = now.UtcDateTime;
        var month = new DateTimeOffset(utc.Year, utc.Month, 1, 0, 0, 0, TimeSpan.Zero);
        var endpoint = openAI
            ? "https://api.openai.com/v1/organization/costs?bucket_width=1d&limit=31&start_time=" + month.ToUnixTimeSeconds()
            : "https://api.anthropic.com/v1/organizations/analytics/cost?starting_at=" +
                Uri.EscapeDataString(month.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
        decimal total = 0;
        string? currency = null, page = null;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        do
        {
            var json = await get(endpoint + (page == null ? "" : "&page=" + Uri.EscapeDataString(page)));
            var rows = json["data"].Rows;
            var values = openAI ? rows.SelectMany(day => day["results"].Rows).Select(row => row["amount"])
                : rows.Select(row => row["cost"]);
            foreach (var item in values)
            {
                var code = item["currency"].Currency();
                if (currency != null && code != currency) throw LimitsException.Invalid();
                currency = code;
                total += item[openAI ? "value" : "amount"].Amount;
            }
            if (!json["has_more"].True) break;
            page = json["next_page"].Text;
            if (page is not { Length: <= 2048 } || seen.Count >= 100 || !seen.Add(page)) throw LimitsException.Invalid();
        } while (true);
        var s = new Snapshot { Note = "Расход с начала месяца по UTC. Остаток баланса недоступен." };
        s.Amounts.Add(new("Потрачено за месяц", openAI ? total : total / 100, currency ?? "USD", false));
        return s;
    }
}

public static class Hermes
{
    public static string Read(DateTimeOffset now)
    {
        var home = Environment.GetEnvironmentVariable("HERMES_HOME");
        if (string.IsNullOrWhiteSpace(home)) home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".hermes");
        if (!Path.IsPathFullyQualified(home) || home.StartsWith(@"\\", StringComparison.Ordinal)) throw LimitsException.Login();
        return FromDirectory(home, now);
    }

    public static string FromDirectory(string home, DateTimeOffset now)
    {
        var paths = new List<string> { Path.Combine(home, "auth.json"), Path.Combine(home, "shared", "nous_auth.json") };
        var profiles = Path.Combine(home, "profiles");
        if (Directory.Exists(profiles))
            paths.AddRange(Directory.EnumerateDirectories(profiles).Take(100).Select(dir => Path.Combine(dir, "auth.json")));
        var entries = new List<J>();
        foreach (var path in paths)
        {
            try
            {
                if (!File.Exists(path) || new FileInfo(path).Length > 4_194_304) continue;
                var file = J.Parse(File.ReadAllText(path, Encoding.UTF8));
                entries.Add(file["providers"]["nous"]);
                entries.AddRange(file["credential_pool"]["nous"].Items);
                if (Path.GetFileName(path) == "nous_auth.json") entries.Add(file);
            }
            catch (Exception e) when (e is UnauthorizedAccessException or IOException or LimitsException) { }
        }
        return Choose(entries, now);
    }

    private static string Choose(IEnumerable<J> entries, DateTimeOffset now)
    {
        bool expired = false;
        foreach (var place in entries.OrderByDescending(j => j["expires_at"].Date))
        {
            if (place["access_token"].Text is not { } token) continue;
            if (place["expires_at"].Exists && (place["expires_at"].Date is not { } until || until <= now.AddMinutes(1)))
            {
                expired = true;
                continue;
            }
            return token;
        }
        throw new LimitsException(expired ? "Вход устарел. Откройте Hermes для обновления." : "Войдите в Nous Portal через Hermes Agent.");
    }
}
