import Foundation

// Services with a documented way to read the balance: a key and one request.

enum DeepSeek {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let key = try context.requireSecret()
        let answer = try await context.get(URL(web: "https://api.deepseek.com/user/balance"), bearer: key).checked().json()
        return try parse(answer, now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        guard case .array(let rows) = json["balance_infos"] else { throw FetchError.badFormat("нет баланса") }
        // An account can hold dollars and yuan at once. They are shown apart, never added up.
        let balances = rows.compactMap { row -> Balance? in
            guard let amount = row["total_balance"].double, let currency = row["currency"].string else { return nil }
            return Balance(id: currency, title: "Баланс \(currency)", amount: amount, unit: .money(currency))
        }
        let sorted = balances.sorted { $0.amount > $1.amount }
        // An account that never had money has no rows. Rows that cannot be read are another matter.
        if sorted.isEmpty && !rows.isEmpty { throw FetchError.badFormat("нет суммы баланса") }
        return Snapshot(balances: sorted.isEmpty ? [Balance(id: "USD", title: "Баланс", amount: 0, unit: .money("USD"))] : sorted,
                        fetchedAt: now)
    }
}

enum OpenRouter {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let key = try context.requireSecret()
        let about = try await context.get(URL(web: "https://openrouter.ai/api/v1/key"), bearer: key).checked().json()
        // Some keys may not read the balance. The key's own limit is still worth showing.
        let credits = try await context.get(URL(web: "https://openrouter.ai/api/v1/credits"), bearer: key)
        let mayNotRead = credits.status == 401 || credits.status == 403
        let balance = mayNotRead ? .null : try credits.checked().json()
        return try parse(key: about["data"], credits: balance["data"], now: context.now)
    }

    static func parse(key: JSON, credits: JSON, now: Date) throws -> Snapshot {
        guard !key.object.isEmpty else { throw FetchError.badFormat("нет сведений о ключе") }
        var windows: [LimitWindow] = []
        if let limit = key["limit"].double, limit > 0, let left = key["limit_remaining"].double {
            let stated = key["budgets"].array.first { $0["scope"].string == "key_limit" }?["resets_at"].date
            let (kind, title, reset): (LimitWindow.Kind, String, Date?) = switch key["limit_reset"].string {
            case "daily": (.daily, "Ключ, день", UTC.nextDay(after: now))
            case "weekly": (.weekly, "Ключ, неделя", UTC.nextWeek(after: now))
            case "monthly": (.monthly, "Ключ, месяц", UTC.nextMonth(after: now))
            default: (.other, "Лимит ключа", nil)
            }
            windows.append(LimitWindow(id: "key", kind: kind, title: title, usedFraction: (limit - left) / limit,
                                       used: limit - left, limit: limit, unit: .money("USD"), resetsAt: stated ?? reset))
        }
        var balances: [Balance] = []
        if let bought = credits["total_credits"].double, let used = credits["total_usage"].double {
            balances.append(Balance(id: "credits", title: "Баланс", amount: bought - used, unit: .money("USD")))
        }
        let figures = [("usage_monthly", "Потрачено за месяц"), ("usage_weekly", "Потрачено за неделю"), ("usage_daily", "Потрачено сегодня")]
            .compactMap { field, title in
                key[field].double.map { Figure(id: field, title: title, amount: $0, unit: .money("USD")) }
            }
        return Snapshot(windows: windows, balances: balances, figures: figures,
                        note: balances.isEmpty ? "Этому ключу баланс не виден: нужен ключ управления с правом Billing: Read Only." : nil,
                        fetchedAt: now)
    }
}

enum ElevenLabs {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let key = try context.requireSecret()
        let response = try await context.get(URL(web: "https://api.elevenlabs.io/v1/user/subscription"), headers: ["xi-api-key": key])
        if response.status == 401 || response.status == 403 {
            let detail = (try? response.json())?["detail"] ?? .null
            let reason = detail.first("code", "status").string ?? ""
            if reason.contains("permission") || detail["message"].string?.lowercased().contains("user_read") == true {
                throw FetchError.forbidden("Для ключа разрешите доступ к данным пользователя (User → Access).")
            }
            throw FetchError.notSignedIn
        }
        return try parse(try response.checked().json(), now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        guard let used = json["character_count"].double, let limit = json["character_limit"].double else {
            throw FetchError.badFormat("нет числа кредитов")
        }
        let period = json["character_refresh_period"].string ?? ""
        let title = period.isEmpty || period.hasPrefix("monthly") ? "Месяц" : "Период"
        let window = LimitWindow(id: "credits", kind: .monthly, title: title, usedFraction: limit > 0 ? used / limit : 1,
                                 used: used, limit: limit, unit: .credits, resetsAt: json["next_character_count_reset_unix"].date)
        return Snapshot(plan: json["tier"].string?.planName, windows: [window], fetchedAt: now)
    }
}

/// The prepaid API of Moonshot, which is separate from the Kimi subscription.
enum Moonshot {
    static func fetch(_ context: FetchContext, host: String, currency: String) async throws -> Snapshot {
        let key = try context.requireSecret()
        guard let url = URL(string: "https://\(host)/v1/users/me/balance") else { throw FetchError.offline }
        return try parse(try await context.get(url, bearer: key).checked().json(), currency: currency, now: context.now)
    }

    static func parse(_ json: JSON, currency: String, now: Date) throws -> Snapshot {
        guard let available = json["data"]["available_balance"].double else { throw FetchError.badFormat("нет баланса") }
        var balances = [Balance(id: "available", title: "Баланс", amount: available, unit: .money(currency))]
        if let voucher = json["data"]["voucher_balance"].double, voucher > 0 {
            balances.append(Balance(id: "voucher", title: "Из них подарочные", amount: voucher, unit: .money(currency)))
        }
        if let cash = json["data"]["cash_balance"].double, cash < 0 {
            balances.append(Balance(id: "debt", title: "Долг", amount: cash, unit: .money(currency)))
        }
        return Snapshot(balances: balances, fetchedAt: now)
    }
}
