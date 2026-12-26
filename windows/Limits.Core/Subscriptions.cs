namespace Limits.Core;

public static partial class Readings
{
    public static Snapshot ChatGpt(J json, bool site, DateTimeOffset now)
    {
        var details = json["rateLimitsByLimitId"];
        var main = site ? json : json["rateLimits"].Exists ? json["rateLimits"] : details["codex"];
        var s = new Snapshot { Plan = main[site ? "plan_type" : "planType"].Plan };
        void Append(J pair, string? suffix)
        {
            foreach (var key in new[] { "primary", "secondary" })
            {
                var w = pair[site ? key + "_window" : key];
                if (w[site ? "used_percent" : "usedPercent"].Number is not { } used) continue;
                var seconds = site ? w["limit_window_seconds"].Number : w["windowDurationMins"].Number * 60;
                var reset = w[site ? "reset_at" : "resetsAt"].Date;
                if (site && reset == null && w["reset_after_seconds"].Number is >= 0 and <= 31_622_400)
                    reset = now.AddSeconds(w["reset_after_seconds"].Required);
                s.Add(Period(seconds ?? 18000, suffix), used / 100, reset, suffix != null);
            }
        }
        Append(site ? main["rate_limit"] : main, null);
        if (site)
        {
            foreach (var row in json["additional_rate_limits"].Items)
                Append(row["rate_limit"], row.First("limit_name","metered_feature").Label ?? "Другое");
            var individual = json["spend_control"]["individual_limit"];
            if (individual["used_percent"].Number is { } used) s.Add("Личный лимит", used / 100, individual["reset_at"].Date);
        }
        else
        {
            foreach (var (id, row) in details.Fields.OrderBy(x => x.Name, StringComparer.Ordinal))
                if (id != "codex") Append(row, row["limitName"].Label ?? (id.Length <= 60 ? id : "Другое"));
            var individual = main["individualLimit"];
            if (individual["remainingPercent"].Number is { } left) s.Add("Личный лимит", 1 - left / 100, individual["resetsAt"].Date);
        }
        var credits = main["credits"];
        if (credits[site ? "has_credits" : "hasCredits"].True && !credits["unlimited"].True && credits["balance"].Money is { } balance)
            s.Amounts.Add(new("Кредиты", balance, "кр."));
        return s.Checked();
    }

    public static Snapshot StatusLine(J data, DateTimeOffset now)
    {
        var s = new Snapshot { Fetched = now, Note = "Обновляется во время работы в Claude Code." };
        foreach (var (field, label) in new[] { ("five_hour", "5 часов"), ("seven_day", "Неделя") })
        {
            var item = data["rate_limits"][field];
            if (item["used_percentage"].Number is { } used)
                s.Add(label, used / 100, item["resets_at"].Date);
        }
        return s.Checked();
    }

    public static Snapshot Grok(J data)
    {
        switch (data["status"].Text)
        {
            case "ok": break;
            case "managedByTeam": throw new LimitsException("Лимитами управляет команда.");
            case "apiKey" or "modelEndpoint" or "selfMetered": throw new LimitsException("У этого подключения нет лимита подписки.");
            default: throw LimitsException.Invalid();
        }
        var s = new Snapshot { Plan = data["plan"].Plan };
        s.Add(data["period"].Text == "monthly" ? "Месяц" : "Неделя", data["usedPercent"].Required / 100, data["resetsAt"].Date);
        var extra = data["payAsYouGo"];
        if (extra["usedCents"].Money is { } spent)
        {
            if (extra["limitCents"].Number is > 0)
                s.Add("Сверх лимита", (double)spent / extra["limitCents"].Required, extra: true);
            else if (spent > 0) s.Amounts.Add(new("Сверх лимита", spent / 100, "USD", false));
        }
        return s;
    }

    public static Snapshot Muse(J json, bool site)
    {
        var s = new Snapshot();
        if (site)
        {
            var sub = json["subscription"];
            s.Plan = sub["tier"]["name"].Label;
            s.Add("Неделя", sub["usage"]["percentUsed"].Required / 100, sub["usage"]["resetsAt"].Date);
            if (sub["topupBalance"].Money is > 0)
                s.Amounts.Add(new("Докуплено", sub["topupBalance"].Amount / 1_000_000, "USD"));
        }
        else
        {
            if (json["reason"].Text == "not_logged_in") throw LimitsException.Login();
            var allowance = json["allowance"];
            s.Plan = allowance["tier"].Label;
            s.Fetched = allowance["asOfMs"].Date ?? s.Fetched;
            var session = allowance["window"];
            var week = allowance["weekly"];
            if (session["usedPercent"].Number is { } used)
                s.Add(Period((session["windowDurationMins"].Number ?? 300) * 60), used / 100, session["resetsAtMs"].Date);
            if (week["usedPercent"].Number is { } weekly) s.Add("Неделя", weekly / 100, week["resetsAtMs"].Date);
        }
        return s.Checked();
    }

    public static Snapshot Antigravity(J data)
    {
        var s = new Snapshot();
        var groups = data["command"]["data"]["groups"].Items;
        foreach (var group in groups.Any() ? groups : data["groups"].Items)
        {
            var name = group.First("name", "displayName").Label;
            var suffix = name?.Contains("gemini", StringComparison.OrdinalIgnoreCase) == true
                ? null : name?.Replace(" models", "", StringComparison.OrdinalIgnoreCase);
            foreach (var item in group["buckets"].Items)
            {
                if (item["disabled"].True || item.First("remaining_fraction","remainingFraction").Number is not { } left) continue;
                s.Add(Period(item["window"].Text == "weekly" ? 604800 : 18000, suffix),
                    1 - left, item.First("reset_time","resetTime").Date, !string.IsNullOrWhiteSpace(suffix));
            }
        }
        return s.Checked();
    }

    public static Snapshot Qwen(J data)
    {
        var plan = data["individual"];
        if (plan["status"].Text == "not_subscribed") throw new LimitsException("На этом аккаунте нет Token Plan.");
        if (plan["status"].Text != "active") throw LimitsException.Invalid();
        var s = new Snapshot { Plan = plan["specCode"].Plan };
        foreach (var (field, title) in new[] { ("weeklyCredits", "Неделя"), ("monthlyCredits", "Месяц") })
            if (plan[field]["usedPct"].Number is { } used) s.Add(title, used / 100, plan[field]["resetTime"].Date);
        return s.Checked();
    }

    public static Snapshot Alibaba(J data, bool coding, bool site)
    {
        if (site)
        {
            var budget = 10000;
            J Find(J node, int depth)
            {
                if (depth > 10 || --budget < 0) return default;
                if (node.First("code","errorCode").Text is "ConsoleNeedLogin" or "BailianGateway.Login.NotLogined" or "NO_LOGIN")
                    throw LimitsException.Login();
                if (coding ? node.First("per5HourTotalQuota","perWeekTotalQuota","perBillMonthTotalQuota").Exists
                    : node.First("per5HourPercentage","per1WeekPercentage","per1MonthPercentage").Exists) return node;
                if (node.Text is { } text && (text.StartsWith('{') || text.StartsWith('[')))
                {
                    J nested;
                    try { nested = J.Parse(text); } catch (LimitsException) { return default; }
                    return Find(nested, depth + 1);
                }
                foreach (var part in node.Items.Concat(node.Fields.Select(f => f.Value)))
                {
                    var found = Find(part, depth + 1);
                    if (found.Exists) return found;
                }
                return default;
            }
            data = Find(data, 0);
        }
        var s = new Snapshot { Plan = data["instanceType"].Plan };
        if (coding)
        {
            foreach (var (key, label) in new[] { ("per5Hour","5 часов"), ("perWeek","Неделя"), ("perBillMonth","Месяц") })
            {
                var used = site ? data[key + "UsedQuota"].Number : data[key]["usedQuota"].Number;
                var total = site ? data[key + "TotalQuota"].Number : data[key]["totalQuota"].Number;
                var reset = site ? data[key + "QuotaNextRefreshTime"].Date : data[key]["resetTime"].Date;
                if (used != null && total > 0) s.Add(label, used.Value / total.Value, reset,
                    detail: $"{Math.Max(0, total.Value - used.Value):N0} из {total:N0} запросов");
            }
        }
        else
        {
            if (data["hasQuotaData"].Exists && !data["hasQuotaData"].True) throw new LimitsException("На этом аккаунте нет Token Plan.");
            foreach (var (key, label) in new[] { ("per5Hour","5 часов"), ("per1Week","Неделя"), ("per1Month","Месяц") })
                if (data[key + "Percentage"].Number is { } used) s.Add(label, used, data[key + "ResetTime"].Date);
        }
        return s.Checked();
    }
}
