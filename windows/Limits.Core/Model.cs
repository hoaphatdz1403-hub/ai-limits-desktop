using System.Globalization;
using System.Text.Json.Serialization;

namespace Limits.Core;

public enum Method { Api, Codex, Grok, Antigravity, Muse, Qwen, Bailian, Hermes, Web, StatusLine, Manual }
public sealed record Connection(Method Kind, string Title, string Variant = "", string? Url = null);
public sealed record Service(string Id, string Name, string Icon, string Color, string Help, Connection[] Ways)
{
    public override string ToString() => Name;
    public bool IsApi => Id.EndsWith("-api", StringComparison.Ordinal) || Id is "deepseek" or "openrouter";
}

public static class Catalog
{
    private static Connection Key(string title = "Ключ API", string region = "") => new(Method.Api, title, region);
    private static Connection Web(string title, string url, string region = "") => new(Method.Web, title, region, url);
    private static readonly Connection Manual = new(Method.Manual, "Указать вручную");
    private static Connection[] Alibaba() =>
    [
        new(Method.Bailian, "Bailian CLI (bl)"),
        Web("Alibaba Cloud", "https://modelstudio.console.alibabacloud.com/", "global"),
        Web("Aliyun, Китай", "https://bailian.console.aliyun.com/", "china"), Manual
    ];

    public static readonly Service[] All =
    [
        new("chatgpt", "ChatGPT", "G", "#098467", "Войдите в Codex на этом компьютере с подпиской ChatGPT.",
            [new(Method.Codex, "Codex CLI"), Web("Войти на chatgpt.com", "https://chatgpt.com/auth/login"), Manual]),
        new("claude", "Claude", "C", "#BD5E36", "Claude Code может передавать лимиты через строку состояния.",
            [new(Method.StatusLine, "Строка состояния Claude Code"), Manual]),
        new("grok", "Grok и Grok Build", "X", "#344355", "Нужен Grok Build 2.0 или новее. Вход через grok login.",
            [new(Method.Grok, "Grok Build"), Manual]),
        new("gemini", "Gemini", "Ge", "#336AD5", "Показывает лимиты Antigravity CLI 1.5.22+. Вход через agy login.",
            [new(Method.Antigravity, "Antigravity CLI"), Manual]),
        new("muse", "Muse", "M", "#1260DD", "Войдите в Muse Code на этом компьютере.",
            [new(Method.Muse, "Muse Code"), Web("Войти на muse.ai", "https://muse.ai/"), Manual]),
        new("kimi", "Kimi Code", "K", "#354057", "Используйте ключ Kimi Code с действующей подпиской.",
            [Key("Ключ с kimi.ai", "global"), Key("Ключ с kimi.com, Китай", "china"), Manual]),
        new("opencode-go", "OpenCode Go", "O", "#6245BC", "В консоли OpenCode достаточно права Models only.", [Key(), Manual]),
        new("qwen-token-plan", "Qwen Token Plan", "Q", "#584DC5", "Войдите через qwencloud auth login.",
            [new(Method.Qwen, "QwenCloud CLI"), Web("QwenCloud", "https://home.qwencloud.com/analytics/token-plan"), Manual]),
        new("alibaba-token-plan", "Alibaba Token Plan", "A", "#BF5704", "Войдите в Bailian CLI или в консоль Alibaba.", Alibaba()),
        new("alibaba-coding-plan", "Alibaba Coding Plan", "Ac", "#B95B0B", "Нужен действующий Coding Plan.", Alibaba()),
        new("nous", "Nous Research (Hermes)", "N", "#226554", "Используется локальный вход Hermes Agent в Nous Portal. Приложение не обновляет токены Hermes.",
            [new(Method.Hermes, "Hermes Agent на этом компьютере"), Manual]),
        new("elevenlabs", "ElevenLabs", "11", "#242937", "Включите только доступ User для отдельного ключа в ElevenLabs.", [Key(), Manual]),
        new("hark", "Hark", "H", "#8F4E32", "Введите остаток в процентах.", [Manual]),
        new("nubobot", "NuboBot", "Nb", "#305D99", "Введите остаток и общий лимит в кредитах.", [Manual]),
        new("deepseek", "DeepSeek", "D", "#2465C7", "Баланс показывается отдельно для каждой валюты.", [Key()]),
        new("openrouter", "OpenRouter", "R", "#626D81", "Ключ может показывать свой расход без общего баланса.", [Key()]),
        new("xai-api", "Grok API (xAI)", "X", "#344355", "Нужен ключ управления командой с правом чтения баланса.", [Key("Ключ управления xAI")]),
        new("moonshot-api", "Kimi API (Moonshot)", "K", "#354057", "Используйте ключ платформы Kimi API.",
            [Key("Ключ с platform.kimi.ai", "global"), Key("Ключ с platform.kimi.com, Китай", "china")]),
        new("openai-api", "OpenAI API", "G", "#098467", "Расход за текущий месяц. Нужен ключ администратора с доступом к расходам.", [Key("Ключ администратора")]),
        new("claude-api", "Claude API", "C", "#BD5E36", "Расход за текущий месяц. Нужен ключ администратора с доступом к аналитике.", [Key("Ключ администратора")])
    ];

    public static Service Get(string id) => All.FirstOrDefault(s => s.Id == id)
        ?? throw new LimitsException("Неизвестный сервис. Обновите приложение.");
}

public sealed class LimitsException(string message, TimeSpan? retry = null) : Exception(message)
{
    public TimeSpan? Retry { get; } = retry;
    public static LimitsException Invalid() => new("Сервис вернул неожиданные данные. Проверьте подписку или обновите приложение.");
    public static LimitsException Login() => new("Проверьте вход в сервис или срок действия ключа.");
}

public sealed record Meter(string Name, double Left, DateTimeOffset? Reset = null, bool Extra = false, string? Detail = null)
{
    public bool Expired(DateTimeOffset now) => Reset <= now;
    public int Level => Left <= 0 ? 0 : Left < .1 - 1e-10 ? 1 : Left < .3 - 1e-10 ? 2 : 3;
    public string Percent => Left <= 0 ? "0%" : Left >= 1 ? "100%" :
        $"{Math.Clamp(Math.Round(Left * 100, MidpointRounding.AwayFromZero), 1, 99):0}%";
}

public sealed record Figure(string Title, decimal Value, string Unit, bool IsBalance = true)
{
    public string Format() => $"{Value.ToString("#,0.00", CultureInfo.GetCultureInfo("ru-RU"))} {Unit}";
}

public sealed class Snapshot
{
    public DateTimeOffset Fetched { get; set; } = DateTimeOffset.UtcNow;
    public string? Plan { get; set; }
    public string? Note { get; set; }
    public List<Meter> Limits { get; set; } = [];
    public List<Figure> Amounts { get; set; } = [];
    public Meter? Tightest(DateTimeOffset now) => Limits.Where(x => !x.Expired(now))
        .OrderBy(x => x.Extra).ThenBy(x => x.Left).FirstOrDefault();
    public void Add(string name, double used, DateTimeOffset? reset = null, bool extra = false, string? detail = null)
    {
        if (!double.IsFinite(used)) throw LimitsException.Invalid();
        Limits.Add(new(name, Math.Clamp(1 - used, 0, 1), reset, extra, detail));
    }
    public Snapshot Checked()
    {
        if (Limits.Count == 0 && Amounts.Count == 0) throw new LimitsException("Нет доступных данных о лимитах.");
        return this;
    }
}

public sealed class Account
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public required string ServiceId { get; init; }
    public string Label { get; set; } = "";
    public Method Kind { get; init; }
    public string Variant { get; init; } = "";
    public Guid? WebProfile { get; init; }
    [JsonIgnore] public Guid ProfileId => WebProfile ?? Id;
    public string? Key { get; set; }
    public ManualEntry? Entry { get; set; }
    public Snapshot? Last { get; set; }
    public DateTimeOffset? NextAttempt { get; set; }
    [JsonIgnore] public string? Error { get; set; }
    [JsonIgnore] public Service Service => Catalog.Get(ServiceId);
    [JsonIgnore] public Connection Connection => Service.Ways.FirstOrDefault(c => c.Kind == Kind && c.Variant == Variant)
        ?? throw new LimitsException("Способ подключения не поддерживается.");
    [JsonIgnore] public string Name => Service.Name + (Label.Length == 0 ? "" : " · " + Label);
    public override string ToString() => Name;
}

public sealed record ManualEntry(double Remaining, double Total, DateTime Reset, bool Monthly, DateTimeOffset Entered)
{
    public Snapshot Read(DateTimeOffset now)
    {
        if (!double.IsFinite(Total) || !double.IsFinite(Remaining) || Total <= 0 || Remaining < 0 || Remaining > Total ||
            Reset.Year < 1900 || Reset.Year > 9900) throw new LimitsException("Проверьте остаток, общий лимит и дату сброса.");
        var next = Reset;
        var renewed = false;
        for (int i = 1; next <= now.LocalDateTime; ++i)
        {
            if (next > Entered.LocalDateTime) renewed = true;
            next = Monthly ? Reset.AddMonths(i) : Reset.AddDays(7 * i);
        }
        var result = new Snapshot { Fetched = Entered, Note = renewed ? "После сброса уточните остаток вручную." : "Указано вручную" };
        var left = renewed ? Total : Remaining;
        result.Add(Monthly ? "Месяц" : "Неделя", 1 - left / Total, new DateTimeOffset(next), detail: $"{left:N0} из {Total:N0}");
        return result;
    }
}

public sealed class Preferences
{
    public int Interval { get; set; } = 5;
    public bool Notify { get; set; } = true;
    public bool Digits { get; set; } = true;
    public Guid? Pinned { get; set; }
    public List<Account> Accounts { get; set; } = [];
    public (Account? Account, Meter? Meter) Headline(DateTimeOffset now)
    {
        var pin = Accounts.Find(a => a.Id == Pinned);
        if (pin != null) return (pin, pin.Last?.Tightest(now));
        var pair = Accounts.Select(a => (Account: a, Meter: a.Last?.Tightest(now)))
            .Where(p => p.Meter != null).OrderBy(p => p.Meter!.Left).FirstOrDefault();
        return pair.Account != null ? pair : (Accounts.FirstOrDefault(a => a.Last?.Amounts.Count > 0), null);
    }
}
