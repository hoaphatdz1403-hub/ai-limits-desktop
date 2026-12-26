using Limits.Core;
using System.Globalization;
using System.Net;
using System.Text;
using System.Text.Json;

// Everything below is synthetic. No external requests, installed clients or user profile needed.
var now = new DateTimeOffset(2026, 1, 31, 14, 30, 0, TimeSpan.Zero);
var passed = 0;
void Check(bool ok, string name)
{
    if (!ok) throw new InvalidOperationException("FAILED: " + name);
    ++passed;
    Console.WriteLine("PASS " + name);
}
void Rejected(Action run, string name)
{
    try { run(); } catch (LimitsException) { Check(true, name); return; }
    throw new InvalidOperationException("Accepted invalid data: " + name);
}
async Task Failure(Func<Task> run, string name, Func<LimitsException, bool>? verify = null)
{
    try { await run(); } catch (LimitsException e) { Check(verify?.Invoke(e) != false, name); return; }
    throw new InvalidOperationException("Expected error: " + name);
}
static Account Link(string id, Method kind = Method.Api, string variant = "") =>
    new() { ServiceId = id, Kind = kind, Variant = variant, Key = kind == Method.Api ? "test" : null };
static J Json(string s) => J.Parse(s);
static HttpResponseMessage Reply(string text, int code = 200) =>
    new((HttpStatusCode)code) { Content = new StringContent(text, Encoding.UTF8, "application/json") };

CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("ru-RU");
Check(Catalog.All.Length == 20 && Catalog.All.Select(x => x.Id).Distinct().Count() == 20, "catalog IDs");
foreach (var service in Catalog.All)
{
    Check(service.Ways.Length > 0 && service.Ways.All(c => Link(service.Id, c.Kind, c.Variant).Connection == c
        && (c.Kind != Method.Web || (c.Url != null && new Uri(c.Url).Scheme == "https"))), service.Name + " connections");
}
Rejected(() => _ = Link("chatgpt").Connection, "cross-service key refused");
Rejected(() => _ = Catalog.Get("unknown"), "unknown service");
Check(Json("1.23").Money == 1.23m && Json("\"1.23\"").Money == 1.23m, "decimal independent of locale");
Check(Json("1e999").Number == null && Json("1e100").Date == null && Json("0").Date == null, "oversized dates and numbers");
Check(Json("1700000000000").Date == Json("1700000000").Date && Json("\"2026-01-31T14:30:00Z\"").Date == now, "ISO, milliseconds and seconds");
Rejected(() => Json("["), "malformed JSON");
Rejected(() => new Snapshot().Add("x", double.NaN), "nonfinite ratio");
Check(new Meter("", .0001).Percent == "1%" && new Meter("", .9999).Percent == "99%", "rounding never conceals remaining amount");
Check(new Meter("", .1).Level == 2 && new Meter("", .3).Level == 3, "threshold boundaries");
Check(Readings.Period(18000) == "5 часов" && Readings.Period(604800) == "Неделя" &&
    Readings.Period(double.PositiveInfinity) == "Период", "duration bounds");

var codex = CommandLine.Parse(Link("chatgpt", Method.Codex), Json("""
    {"id":2,"result":{"rateLimitsByLimitId":{"codex":{"planType":"PLUS","primary":{"usedPercent":40,"windowDurationMins":10080},
    "secondary":{"usedPercent":10,"windowDurationMins":300},"individualLimit":{"remainingPercent":70},
    "credits":{"hasCredits":true,"balance":"1.25"}},"addon":{"primary":{"usedPercent":95}}}}}
    """), now);
Check(codex.Plan == "Plus" && codex.Limits.Count == 4 && codex.Amounts.Single().Value == 1.25m, "Codex alternative schema, credits");
Check(codex.Tightest(now)?.Name == "Неделя" && codex.Tightest(now)?.Percent == "60%", "Codex main before addon");
var web = Readings.ChatGpt(Json("""
    {"rate_limit":{"primary_window":{"used_percent":12,"reset_after_seconds":900}},"additional_rate_limits":[
    {"limit_name":"Bonus","rate_limit":{"secondary_window":{"used_percent":35}}}],"spend_control":{"individual_limit":{"used_percent":4}}}
    """), true, now);
Check(web.Limits.Count == 3 && web.Limits.First().Reset == now.AddMinutes(15), "ChatGPT website");
var rpc = new StringReader("banner\n{\"method\":\"update\"}\n{ \"id\" : 20,\"result\":{} }\n{ \"id\": 2,\"result\":{} }\n");
Check(Json(await CommandLine.Reply(rpc, 2, default))["id"].Number == 2, "RPC notifications and ID boundaries");
await Failure(() => CommandLine.Reply(new StringReader(""), 2, default), "RPC end of stream");
await Failure(() => CommandLine.ReadBounded(new StringReader(new string('x', 4_194_305)), default), "bounded output");
Rejected(() => CommandLine.Parse(Link("chatgpt", Method.Codex), Json("""{"id":2,"error":{"message":"private"}}"""), now), "RPC refused");
var status = Readings.StatusLine(Json("""{"token":"discard","rate_limits":{"five_hour":{"used_percentage":9},"seven_day":{"used_percentage":2}}}"""), now);
Check(status.Limits.Count == 2 && !JsonSerializer.Serialize(status).Contains("discard"), "status input filtered");
var grok = Link("grok", Method.Grok);
Check(UsageCommand.For(grok).Supported("grok 2.1.3") && !UsageCommand.For(grok).Supported("1.10"), "Grok version");
var gs = CommandLine.Parse(grok, Json("""{"status":"ok","period":"monthly","usedPercent":15,"payAsYouGo":{"usedCents":500,"limitCents":1000}}"""), now);
Check(gs.Limits.Count == 2 && gs.Limits.First().Name == "Месяц" && gs.Limits.Last().Extra, "Grok monthly and overage");
Rejected(() => Readings.Grok(Json("""{"status":"managedByTeam"}""")), "Grok team");
var agy = Link("gemini", Method.Antigravity);
Check(UsageCommand.For(agy).Supported("agy 1.5.22") && !UsageCommand.For(agy).Supported("agy 1.5.9"), "Antigravity version");
var gem = CommandLine.Parse(agy, Json("""
    {"command":{"data":{"groups":[{"displayName":"Gemini","buckets":[{"remainingFraction":0.8},{"disabled":true,"remainingFraction":0}]},
    {"name":"Other models","buckets":[{"window":"weekly","remaining_fraction":0.1}]}]}}}
    """), now);
Check(gem.Limits.Count == 2 && gem.Tightest(now)?.Percent == "80%" && gem.Limits[1].Extra, "Gemini buckets");
Check(Readings.Muse(Json("""{"allowance":{"window":{"usedPercent":70},"weekly":{"usedPercent":4}}}"""), false).Limits.Count == 2, "Muse CLI");
Check(Readings.Muse(Json("""{"subscription":{"usage":{"percentUsed":50},"topupBalance":1200000}}"""), true).Amounts.Single().Value == 1.2m, "Muse site");
Check(Readings.Qwen(Json("""{"individual":{"status":"active","weeklyCredits":{"usedPct":7},"monthlyCredits":{"usedPct":3}}}""")).Limits.Count == 2, "Qwen");
Rejected(() => Readings.Qwen(Json("""{"individual":{"status":"not_subscribed"}}""")), "Qwen without plan");
Check(Readings.Alibaba(Json("""{"per5HourPercentage":0.01,"per1MonthPercentage":0.45}"""), false, false).Limits[1].Percent == "55%", "Alibaba Token Plan");
Check(Readings.Alibaba(Json("""{"perWeek":{"totalQuota":30,"usedQuota":3}}"""), true, false).Limits.Single().Percent == "90%", "Bailian Coding Plan");
Check(Readings.Alibaba(Json("""{"data":["{\"per1WeekPercentage\":0.37}"]}"""), false, true).Limits.Single().Percent == "63%", "nested console response");
Check(Readings.Alibaba(Json("""{"data":[{"perWeekTotalQuota":10,"perWeekUsedQuota":4}]}"""), true, true).Limits.Single().Percent == "60%", "web Coding Plan");
Rejected(() => Readings.Alibaba(Json("""{"data":{"code":"NO_LOGIN"}}"""), false, true), "web session expired");

var paths = new List<string>();
using var api = new ApiClient(new Fake(req =>
{
    var url = req.RequestUri!;
    if (url.Scheme != "https" || req.Method != HttpMethod.Get) throw new InvalidOperationException("insecure request");
    var path = url.Host + url.AbsolutePath;
    paths.Add(path);
    var auth = req.Headers.Authorization?.Parameter;
    if (url.Host == "api.elevenlabs.io") Check(req.Headers.Contains("xi-api-key") && auth == null, "ElevenLabs header");
    else if (url.Host == "api.anthropic.com") Check(req.Headers.Contains("x-api-key") && auth == null, "Anthropic header");
    else if (auth != "test") throw new InvalidOperationException("unexpected authorization");
    return path switch
    {
        "api.deepseek.com/user/balance" => Reply("""{"balance_infos":[{"currency":"CNY","total_balance":"3"},{"currency":"USD","total_balance":"2"}]}"""),
        "openrouter.ai/api/v1/key" => Reply("""{"data":{"limit":10,"limit_remaining":4,"limit_reset":"weekly","usage_daily":0.02}}"""),
        "openrouter.ai/api/v1/credits" => Reply("{}", 403),
        "api.elevenlabs.io/v1/user/subscription" => Reply("""{"tier":"creator","character_count":750,"character_limit":1000}"""),
        "api.moonshot.cn/v1/users/me/balance" or "api.moonshot.ai/v1/users/me/balance" => Reply("""{"data":{"available_balance":"4.6","voucher_balance":2,"cash_balance":-0.1}}"""),
        "opencode.ai/inference/go/v1/usage" => Reply("""{"usage":{"rolling":{"percent":0,"resetsAt":1900000000},"weekly":{"percent":90}}}"""),
        "api.kimi.ai/coding/v1/usages" or "api.kimi.com/coding/v1/usages" => Reply("""
            {"usages":{"limit_5h":{"used_ratio":0.1},"limit_7d":{"used_ratio":0.2}},
             "limits":[{"window":{"duration":5,"timeUnit":"TIME_UNIT_HOUR"},"detail":{"limit":10,"used":5}}],
             "usage":{"remaining":90,"limit":100},"boosterWallet":{"balance":{"type":"BOOSTER","amountLeft":125000000}}}
            """),
        "portal.nousresearch.com/api/oauth/account" => Reply("""
            {"usage_window":{"gauges":[{"id":"day","used_bp":2222},{"id":"day","used_bp":10000},{"id":"month","used_bp":10001},
            {"id":"top_tier","used_bp":9800}]},"subscription":{"plan":"BASIC"},"purchased_credits_remaining":2}
            """),
        "management-api.x.ai/auth/management-keys/validation" => Reply("""{"scope":"SCOPE_TEAM","scopeId":"example"}"""),
        "management-api.x.ai/v1/billing/teams/example/prepaid/balance" => Reply("""{"total":{"val":"-5000"}}"""),
        "management-api.x.ai/v1/billing/teams/example/postpaid/invoice/preview" => Reply("""{"coreInvoice":{"amountAfterVat":"230","prepaidCreditsUsed":{"val":"50"}}}"""),
        "api.openai.com/v1/organization/costs" when url.Query.Contains("page=a%26b") =>
            Reply("""{"data":[{"results":[{"amount":{"value":2.4,"currency":"usd"}}]}]}"""),
        "api.openai.com/v1/organization/costs" when url.Query.Contains("start_time=1767225600") =>
            Reply("""{"data":[{"results":[{"amount":{"value":"1.2","currency":"USD"}}]}],"has_more":true,"next_page":"a&b"}"""),
        "api.anthropic.com/v1/organizations/analytics/cost" => Reply("""{"data":[{"cost":{"amount":"210","currency":"USD"}}]}"""),
        _ => throw new InvalidOperationException("unexpected mock request")
    };
}));
Task<Snapshot> Fetch(string id, string variant = "") => api.Fetch(Link(id, Method.Api, variant), now, default);
Check((await Fetch("deepseek")).Amounts.Count == 2, "DeepSeek separate currencies");
Check(Readings.DeepSeek(Json("""{"balance_infos":[]}""")).Amounts.Single().Value == 0, "empty balance");
Rejected(() => Readings.DeepSeek(Json("""{"balance_infos":[{}]}""")), "invalid balance");
var router = await Fetch("openrouter");
Check(router.Limits.Single().Reset == new DateTimeOffset(2026,2,2,0,0,0,TimeSpan.Zero) && router.Note != null, "OpenRouter permissions, UTC week");
Check(Readings.OpenRouter(Json("{}"), Json("""{"total_credits":8,"total_usage":2.25}"""), now).Amounts.Single().Value == 5.75m, "OpenRouter net balance");
Check((await Fetch("elevenlabs")).Limits.Single().Percent == "25%", "ElevenLabs remaining");
Check((await Fetch("moonshot-api","china")).Amounts.First().Unit == "CNY" &&
      (await Fetch("moonshot-api","global")).Amounts.First().Unit == "USD", "Moonshot regions");
Check((await Fetch("opencode-go")).Limits.First().Reset == null, "OpenCode inactive rolling window");
foreach (var region in new[] { "china", "global" })
{
    var kimi = await Fetch("kimi",region);
    Check(kimi.Limits.Count == 2 && kimi.Limits[0].Percent == "80%" && kimi.Limits[1].Percent == "50%"
        && kimi.Amounts.Single().Value == 1.25m, "Kimi stricter limit and booster " + region);
}
Check((await Fetch("xai-api")).Amounts.Single().Value == 48.20m, "xAI current invoice");
Check((await Fetch("openai-api")).Amounts.Single().Value == 3.60m, "OpenAI UTC, pagination and encoding");
Check((await Fetch("claude-api")).Amounts.Single().Value == 2.10m, "API cents");
var nous = await api.Fetch(Link("nous",Method.Hermes), now, default, () => "test");
Check(nous.Limits.Count == 2 && nous.Tightest(now)?.Percent == "78%" && nous.Plan == "Basic", "Hermes distinct valid gauges");
Check(Readings.Nous(Json("""{"subscription":{"monthly_credits":40,"credits_remaining":10}}""")).Limits.Single().Percent == "25%", "Hermes credits fallback");
var fake = Directory.CreateTempSubdirectory("limits-tests-").FullName;
try
{
    var auth = Path.Combine(fake, "auth.json");
    var source = """{"providers":{"nous":{"access_token":"old","expires_at":1700000000}}}""";
    File.WriteAllText(auth, """{"access_token":"unrelated","providers":{"other":{"access_token":"unrelated"}}}""");
    Rejected(() => Hermes.FromDirectory(fake, now), "unrelated login ignored");
    File.WriteAllText(auth, source);
    Rejected(() => Hermes.FromDirectory(fake, now), "expired Hermes credential");
    var profile = Directory.CreateDirectory(Path.Combine(fake, "profiles", "sample"));
    File.WriteAllText(Path.Combine(profile.FullName, "auth.json"),
        """{"credential_pool":{"nous":[{"access_token":"new","expires_at":2000000000}]}}""");
    Check(Hermes.FromDirectory(fake, now) == "new" && File.ReadAllText(auth) == source, "read-only Hermes profile selection");
}
finally { Directory.Delete(fake, true); }
using var loop = new ApiClient(new Fake(_ => Reply("""{"has_more":true,"next_page":"again","data":[]}""")));
await Failure(() => loop.Fetch(Link("openai-api"),now,default), "repeated pagination token");
using var mixed = new ApiClient(new Fake(_ => Reply("""{"data":[{"results":[{"amount":{"value":1}},{"amount":{"value":2,"currency":"EUR"}}]}]}""")));
await Failure(() => mixed.Fetch(Link("openai-api"),now,default), "mixed currency prevented");
using var limited = new ApiClient(new Fake(_ => { var r = Reply("private error",429); r.Headers.RetryAfter = new(TimeSpan.FromMinutes(2)); return r; }));
await Failure(() => limited.Fetch(Link("deepseek"),now,default), "rate limit and redaction", e => e.Retry == TimeSpan.FromMinutes(2) && !e.Message.Contains("private"));
using var denied = new ApiClient(new Fake(_ => Reply("""{"message":"user_read private value"}""",401)));
await Failure(() => denied.Fetch(Link("elevenlabs"),now,default), "key permission hint", e => e.Message.Contains("User") && !e.Message.Contains("private"));
var badKey = Link("deepseek");
badKey.Key = "invalid\nheader";
await Failure(() => api.Fetch(badKey,now,default), "header injection blocked");

var entry = new ManualEntry(15, 100, now.LocalDateTime.AddDays(1), true, now);
Check(entry.Read(now).Limits.Single().Percent == "15%" && entry.Read(now.AddDays(3)).Limits.Single().Percent == "100%", "manual reset");
Rejected(() => (entry with { Total = 0 }).Read(now), "zero quota");
var prefs = new Preferences { Accounts = [grok, agy] };
grok.Last = gs; agy.Last = gem;
Check(prefs.Headline(now).Account == agy, "smallest remaining quota");
prefs.Pinned = grok.Id;
Check(prefs.Headline(now).Account == grok, "pinned service");
Check(new Snapshot { Limits = [new("expired",0,now)] }.Tightest(now) == null, "expired meter ignored");
Check(JsonSerializer.Deserialize<Preferences>(JsonSerializer.Serialize(prefs))!.Accounts.Count == 2, "model persistence");
Console.WriteLine($"{passed} checks passed. All inputs are synthetic.");

sealed class Fake(Func<HttpRequestMessage,HttpResponseMessage> handle) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        => Task.FromResult(handle(request));
}
