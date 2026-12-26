namespace Limits.Core;

public static partial class Readings
{
    public static Snapshot DeepSeek(J data)
    {
        var s = new Snapshot();
        foreach (var row in data["balance_infos"].Rows)
        {
            var code = row["currency"].Exists ? row["currency"].Currency() : throw LimitsException.Invalid();
            s.Amounts.Add(new("Баланс " + code, row["total_balance"].Amount, code));
        }
        if (s.Amounts.Count == 0) s.Amounts.Add(new("Баланс", 0, "USD"));
        s.Amounts.Sort((a, b) => b.Value.CompareTo(a.Value));
        return s;
    }

    public static Snapshot OpenRouter(J key, J credits, DateTimeOffset now)
    {
        if (!key.IsObject) throw LimitsException.Invalid();
        var s = new Snapshot();
        if (key["limit"].Number is > 0 && key["limit_remaining"].Number is { } left)
        {
            var limit = key["limit"].Required;
            var midnight = new DateTimeOffset(now.UtcDateTime.Date);
            (string title, DateTimeOffset? reset) = key["limit_reset"].Text switch
            {
                "daily" => ("Ключ, день", midnight.AddDays(1)),
                "weekly" => ("Ключ, неделя", midnight.AddDays(7 - ((int)midnight.DayOfWeek + 6) % 7)),
                "monthly" => ("Ключ, месяц", midnight.AddDays(1 - midnight.Day).AddMonths(1)),
                _ => ("Лимит ключа", (DateTimeOffset?)null)
            };
            var stated = key["budgets"].Items.FirstOrDefault(b => b["scope"].Text == "key_limit")["resets_at"].Date;
            s.Add(title, 1 - left / limit, stated ?? reset, detail: $"{left:N2} из {limit:N2} USD");
        }
        if (credits["total_credits"].Money is { } funded && credits["total_usage"].Money is { } spent)
            s.Amounts.Add(new("Баланс", funded - spent, "USD"));
        else s.Note = "Для общего баланса разрешите ключу чтение Billing.";
        foreach (var (field, name) in new[] { ("monthly", "за месяц"), ("weekly", "за неделю"), ("daily", "сегодня") })
            if (key["usage_" + field].Money is { } usage) s.Amounts.Add(new("Расход " + name, usage, "USD", false));
        return s.Checked();
    }

    public static Snapshot ElevenLabs(J data)
    {
        var used = data["character_count"].Required;
        var total = data["character_limit"].Required;
        if (total < 0 || used < 0) throw LimitsException.Invalid();
        var period = data["character_refresh_period"].Text ?? "monthly";
        var s = new Snapshot { Plan = data["tier"].Plan };
        s.Add(period.StartsWith("monthly", StringComparison.Ordinal) ? "Месяц" : "Период",
            total > 0 ? used / total : 1, data["next_character_count_reset_unix"].Date,
            detail: $"{Math.Max(0, total - used):N0} из {total:N0} кредитов");
        return s;
    }

    public static Snapshot Moonshot(J data, string currency)
    {
        var s = new Snapshot();
        s.Amounts.Add(new("Баланс", data["available_balance"].Amount, currency));
        if (data["voucher_balance"].Money is > 0) s.Amounts.Add(new("Из них подарочные", data["voucher_balance"].Amount, currency));
        if (data["cash_balance"].Money is < 0) s.Amounts.Add(new("Долг", data["cash_balance"].Amount, currency));
        return s;
    }

    public static Snapshot Xai(J balance, J preview)
    {
        var cents = -balance["total"]["val"].Amount;
        var s = new Snapshot();
        var invoice = preview["coreInvoice"];
        if (invoice["amountAfterVat"].Money is { } due)
            cents -= due - (invoice["prepaidCreditsUsed"]["val"].Money ?? 0);
        else s.Note = "Расход текущего месяца ещё не учтён.";
        s.Amounts.Add(new("Баланс", cents / 100, "USD"));
        return s;
    }

    public static Snapshot OpenCode(J data)
    {
        var s = new Snapshot();
        foreach (var (key, title) in new[] { ("rolling","5 часов"), ("weekly","Неделя"), ("monthly","Месяц") })
        {
            var row = data["usage"][key];
            if (row["percent"].Number is { } used)
                s.Add(title, used / 100, key == "rolling" && used == 0 ? null : row["resetsAt"].Date);
        }
        return s.Checked();
    }

    public static Snapshot Kimi(J data)
    {
        var s = new Snapshot { Plan = data["user"]["membership"]["level"].Text switch
        {
            "LEVEL_FREE" => "Adagio", "LEVEL_TRIAL" => "Andante", "LEVEL_BASIC" => "Moderato",
            "LEVEL_INTERMEDIATE" => "Allegretto", "LEVEL_ADVANCED" => "Allegro", _ => null
        }};
        foreach (var (field, name) in new[] { ("limit_5h","5 часов"), ("limit_7d","Неделя"), ("limit_month_total","Месяц") })
        {
            var item = data["usages"][field];
            if (item["used_ratio"].Number is { } used) s.Add(name, used, item["reset_time"].Date);
        }
        void Merge(string title, J part)
        {
            if (part["limit"].Number is not > 0) return;
            var limit = part["limit"].Required;
            var used = part["used"].Number / limit ?? (1 - part["remaining"].Number / limit);
            if (used == null || s.Limits.Any(m => m.Name == title && m.Left <= 1 - used)) return;
            s.Limits.RemoveAll(m => m.Name == title);
            s.Add(title, used.Value, part.First("resetTime","reset_time","resetAt","reset_at").Date);
        }
        foreach (var window in data["limits"].Items)
        {
            var unit = window["window"]["timeUnit"].Text switch { "TIME_UNIT_HOUR" => 3600, "TIME_UNIT_DAY" => 86400, _ => 60 };
            if (window["window"]["duration"].Number is > 0)
                Merge(Period(window["window"]["duration"].Required * unit), window["detail"]);
        }
        Merge("Неделя", data["usage"]);
        s.Checked();
        var wallet = data["boosterWallet"];
        if (wallet["balance"]["type"].Text == "BOOSTER" && wallet["balance"]["amountLeft"].Money is > 0)
        {
            var code = wallet["monthlyChargeLimit"]["currency"];
            s.Amounts.Add(new("Дополнительно", wallet["balance"]["amountLeft"].Amount / 100_000_000,
                (code.Exists ? code : wallet["monthlyUsed"]["currency"]).Currency()));
        }
        return s;
    }

    public static Snapshot Nous(J data)
    {
        if (data["error"].Exists) throw LimitsException.Invalid();
        var plan = data["subscription"];
        var s = new Snapshot { Plan = plan["plan"].Plan };
        var ids = new HashSet<string>();
        foreach (var g in data["usage_window"]["gauges"].Items)
        {
            if (g["id"].Label is not { } id || g["used_bp"].Number is not (>= 0 and <= 10000) || !ids.Add(id)) continue;
            var title = id switch { "day" => "День", "week" => "Неделя", "month" => "Месяц",
                "top_tier" => "Большие модели", _ => g["label"].Label ?? id };
            s.Add(title, g["used_bp"].Required / 10000, g["resets_at_ms"].Date, id == "top_tier");
        }
        if (s.Limits.Count == 0 && plan["monthly_credits"].Number is > 0 && plan["credits_remaining"].Number is { } balance)
            s.Add("Месяц", 1 - balance / plan["monthly_credits"].Required, plan["current_period_end"].Date);
        var topUp = data["purchased_credits_remaining"].Money ?? data["paid_service_access"]["purchased_credits_remaining"].Money;
        if (topUp is { } extra && (extra > 0 || s.Limits.Count == 0)) s.Amounts.Add(new("Пополнение", extra, "USD"));
        return s.Checked();
    }
}
