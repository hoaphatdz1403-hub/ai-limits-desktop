import Foundation

/// Claude subscription limits. Anthropic does not let other programs offer a claude.ai sign-in
/// or use its tokens. It does document the status line, to which Claude Code itself hands
/// the limits, so the app reads them there.
public enum Claude {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        guard let text = context.secret, !text.isEmpty else {
            throw FetchError.nothingToShow("Жду данных: напишите что-нибудь в Claude Code, и лимиты появятся здесь.")
        }
        return try parse(try JSON(data: Data(text.utf8)))
    }

    static func parse(_ json: JSON) throws -> Snapshot {
        guard let saved = json["saved_at"].date else { throw FetchError.badFormat("нет времени записи") }
        let limits = json["rate_limits"]
        var windows: [LimitWindow] = []
        if let used = limits["five_hour"]["used_percentage"].double {
            windows.append(.session(used: used / 100, resetsAt: limits["five_hour"]["resets_at"].date))
        }
        if let used = limits["seven_day"]["used_percentage"].double {
            windows.append(.weekly(used: used / 100, resetsAt: limits["seven_day"]["resets_at"].date))
        }
        return Snapshot(windows: windows, note: "Обновляется, пока вы работаете в Claude Code.", fetchedAt: saved)
    }

    // MARK: The status line script

    /// Runs on every status line update: keeps the limits in a file, then lets the
    /// person's previous status line do its work.
    public static func script(output: String, previousCommandFile: String) -> String {
        """
        #!/bin/sh
        # Written by the menu bar app «Лимиты». It keeps the limits that Claude Code reports.
        umask 077
        input=$(cat)
        output=\(quoted(output))
        previous=\(quoted(previousCommandFile))
        if limits=$(printf '%s' "$input" | /usr/bin/plutil -extract rate_limits json -o - - 2>/dev/null); then
          printf '{"saved_at":%s,"rate_limits":%s}' "$(date +%s)" "$limits" > "$output.new" && mv -f "$output.new" "$output"
        fi
        if [ -s "$previous" ]; then
          printf '%s' "$input" | /bin/sh -c "$(cat "$previous")"
        fi

        """
    }

    static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Puts the script into Claude Code's settings. Returns the new settings and the
    /// command that was there before, if any.
    public static func install(script: String, into settings: Data?) throws -> (settings: Data, previous: String?) {
        var fields = try object(settings)
        let command = quoted(script)
        let current = fields["statusLine"] as? [String: Any]
        let existing = current?["command"] as? String
        var line = current ?? [:]
        line["type"] = "command"
        line["command"] = command
        fields["statusLine"] = line
        return (try write(fields), existing == command ? nil : existing)
    }

    /// Takes the script out again and puts the previous command back.
    public static func uninstall(script: String, previous: String?, from settings: Data) throws -> Data? {
        var fields = try object(settings)
        guard var line = fields["statusLine"] as? [String: Any], line["command"] as? String == quoted(script) else { return nil }
        if let previous, !previous.isEmpty {
            line["command"] = previous
            fields["statusLine"] = line
        } else {
            fields["statusLine"] = nil
        }
        return try write(fields)
    }

    private static func object(_ data: Data?) throws -> [String: Any] {
        guard let data, !data.isEmpty else { return [:] }
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // Better to stop than to overwrite a settings file that cannot be read.
            throw FetchError.forbidden("Не могу прочитать настройки Claude Code (~/.claude/settings.json). Проверьте, что файл не повреждён.")
        }
        return fields
    }

    private static func write(_ fields: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

/// What the Claude API cost this month. Anthropic offers no way to read the prepaid balance.
enum ClaudeAPI {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let key = try context.requireSecret()
        guard let month = UTC.calendar.dateInterval(of: .month, for: context.now)?.start else { throw FetchError.offline }
        let start = ISO8601DateFormatter().string(from: month)
        var parts = URLComponents(string: "https://api.anthropic.com/v1/organizations/analytics/cost")!
        parts.queryItems = [URLQueryItem(name: "starting_at", value: start)]
        let response = try await context.get(parts.url!, headers: [
            "x-api-key": key, "anthropic-version": "2026-10-21", "anthropic-beta": "analytics-usage-cost-2026-08-24",
        ])
        if response.status == 403 { throw FetchError.forbidden("Нужен ключ администратора Anthropic, он начинается с sk-ant-admin") }
        return try parse(try response.checked().json(), now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        guard case .array(let rows) = json["data"] else { throw FetchError.badFormat("нет расходов") }
        // The amounts are cents, written as text.
        let currency = json["data"][0]["cost"]["currency"].string?.uppercased() ?? "USD"
        let cents = try rows.reduce(0.0) { sum, row in
            guard let amount = row["cost"]["amount"].double, (sum + amount).isFinite,
                  (row["cost"]["currency"].string?.uppercased() ?? "USD") == currency else {
                throw FetchError.badFormat("нельзя сложить суммы расходов")
            }
            return sum + amount
        }
        return Snapshot(figures: [Figure(id: "month", title: "Потрачено за месяц", amount: cents / 100, unit: .money(currency))],
                        note: "Anthropic не отдаёт остаток баланса, только расход. Данные отстают примерно на 4 часа.", fetchedAt: now)
    }
}
