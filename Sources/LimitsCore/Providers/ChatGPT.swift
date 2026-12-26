import Foundation

/// ChatGPT and Codex draw on one allowance. OpenAI documents "codex app-server" as the way
/// for other programs to work with Codex, so the app asks the installed Codex.
enum ChatGPT {
    static let codex = Command(
        name: "Codex", tool: "codex", arguments: ["-s", "read-only", "-a", "never", "app-server"],
        conversation: [
            .init(send: #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"ai-limits","title":"AI Limits","version":"1.1"}}}"#, answer: #""id":1"#),
            .init(send: #"{"method":"initialized","params":{}}"#, answer: nil),
            .init(send: #"{"id":2,"method":"account/rateLimits/read"}"#, answer: #""id":2"#),
        ],
        install: URL(web: "https://developers.openai.com/codex/cli"), signIn: "codex login")

    static func fetchFromCodex(_ context: FetchContext) async throws -> Snapshot {
        // The answers come one per line, mixed with notifications.
        for line in try context.requireSecret().split(whereSeparator: \.isNewline) {
            guard let message = try? JSON(data: Data(line.utf8)), message["id"].double == 2 else { continue }
            if !message["error"].isNull {
                let reason = message["error"]["message"].string?.lowercased() ?? ""
                if ["authentication required", "not logged in", "401"].contains(where: reason.contains) { throw FetchError.notSignedIn }
                throw FetchError.nothingToShow("Codex не смог узнать лимиты. Попробую позже.")
            }
            return try parseCodex(message["result"], now: context.now)
        }
        throw FetchError.badFormat("Codex не прислал лимиты")
    }

    static func parseCodex(_ json: JSON, now: Date) throws -> Snapshot {
        let main = json["rateLimits"].isNull ? json["rateLimitsByLimitId"]["codex"] : json["rateLimits"]
        var windows = codexWindows(main, id: "main", suffix: nil)
        for (key, limit) in json["rateLimitsByLimitId"].object.sorted(by: { $0.key < $1.key }) where key != "codex" {
            windows += codexWindows(limit, id: key, suffix: limit["limitName"].string ?? key)
        }
        let personal = main["individualLimit"]
        if let left = personal["remainingPercent"].double {
            windows.append(.monthly(id: "personal", title: "Личный лимит", used: 1 - left / 100, resetsAt: personal["resetsAt"].date))
        }
        return try snapshot(plan: main["planType"], windows: windows, credits: main["credits"], hasCredits: "hasCredits", now: now)
    }

    private static func codexWindows(_ limit: JSON, id: String, suffix: String?) -> [LimitWindow] {
        ["primary", "secondary"].compactMap { place in
            let window = limit[place]
            guard let used = window["usedPercent"].double else { return nil }
            // A window is named by its length: on some plans the week comes first.
            return .lasting((window["windowDurationMins"].double ?? 300) * 60, id: "\(id).\(place)", suffix: suffix,
                            used: used / 100, resetsAt: window["resetsAt"].date)
        }
    }

    /// The same figures as the usage page of the site shows.
    static func fetchFromSite(_ context: FetchContext) async throws -> Snapshot {
        let session = try await context.get(URL(web: "https://chatgpt.com/api/auth/session")).signedIn().json()
        guard let token = session["accessToken"].string else { throw FetchError.notSignedIn }
        var headers: [String: String] = [:]
        if let account = session["account"]["id"].string { headers["ChatGPT-Account-Id"] = account }
        let usage = try await context.get(URL(web: "https://chatgpt.com/backend-api/wham/usage"), bearer: token, headers: headers)
        return try parseSite(try usage.signedIn().json(), now: context.now)
    }

    static func parseSite(_ json: JSON, now: Date) throws -> Snapshot {
        var windows = siteWindows(json["rate_limit"], id: "main", suffix: nil, now: now)
        for extra in json["additional_rate_limits"].array {
            let name = extra.first("limit_name", "metered_feature").string ?? "Другое"
            windows += siteWindows(extra["rate_limit"], id: name, suffix: name, now: now)
        }
        let personal = json["spend_control"]["individual_limit"]
        if let used = personal["used_percent"].double {
            windows.append(.monthly(id: "personal", title: "Личный лимит", used: used / 100, resetsAt: personal["reset_at"].date))
        }
        return try snapshot(plan: json["plan_type"], windows: windows, credits: json["credits"], hasCredits: "has_credits", now: now)
    }

    private static func siteWindows(_ limit: JSON, id: String, suffix: String?, now: Date) -> [LimitWindow] {
        ["primary_window", "secondary_window"].compactMap { place in
            let window = limit[place]
            guard let used = window["used_percent"].double else { return nil }
            let reset = window["reset_at"].date ?? window["reset_after_seconds"].double.flatMap { (0...31_622_400).contains($0) ? now.addingTimeInterval($0) : nil }
            return .lasting(window["limit_window_seconds"].double ?? 18000, id: "\(id).\(place)", suffix: suffix,
                            used: used / 100, resetsAt: reset)
        }
    }

    private static func snapshot(plan: JSON, windows: [LimitWindow], credits: JSON, hasCredits: String, now: Date) throws -> Snapshot {
        var balances: [Balance] = []
        if credits[hasCredits].bool == true, credits["unlimited"].bool != true, let left = credits["balance"].double {
            balances.append(Balance(id: "credits", title: "Кредиты", amount: left, unit: .credits))
        }
        if windows.isEmpty && balances.isEmpty { throw FetchError.nothingToShow("У этого аккаунта ChatGPT нет лимитов Codex") }
        return Snapshot(plan: plan.string?.planName, windows: windows, balances: balances, fetchedAt: now)
    }
}

/// What the OpenAI API cost this month. OpenAI offers no way to read the prepaid balance.
enum OpenAIAPI {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let key = try context.requireSecret()
        guard let month = UTC.calendar.dateInterval(of: .month, for: context.now)?.start else { throw FetchError.offline }
        var total = 0.0, currency: String?, page: String?
        var pages = Set<String>()
        repeat {
            var parts = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
            parts.queryItems = [URLQueryItem(name: "start_time", value: String(Int(month.timeIntervalSince1970))),
                                URLQueryItem(name: "bucket_width", value: "1d"), URLQueryItem(name: "limit", value: "31")]
            if let page { parts.queryItems?.append(URLQueryItem(name: "page", value: page)) }
            let response = try await context.get(parts.url!, bearer: key)
            if response.status == 403 { throw FetchError.forbidden("Нужен ключ администратора OpenAI, он начинается с sk-admin-") }
            let json = try response.checked().json()
            guard case .array(let days) = json["data"] else { throw FetchError.badFormat("нет расходов") }
            guard days.allSatisfy({ if case .array = $0["results"] { true } else { false } }) else {
                throw FetchError.badFormat("нет строк расходов")
            }
            for result in days.flatMap({ $0["results"].array }) {
                guard let amount = result["amount"]["value"].double else { throw FetchError.badFormat("нет суммы расходов") }
                let code = result["amount"]["currency"].string?.uppercased() ?? "USD"
                guard currency == nil || code == currency, (total + amount).isFinite else {
                    throw FetchError.badFormat("нельзя сложить суммы расходов")
                }
                currency = code
                total += amount
            }
            if json["has_more"].bool != true { break }
            guard let next = json["next_page"].string, pages.count < 100, pages.insert(next).inserted else {
                throw FetchError.badFormat("не удалось прочитать следующую страницу расходов")
            }
            page = next
        } while page != nil
        return Snapshot(figures: [Figure(id: "month", title: "Потрачено за месяц", amount: total, unit: .money(currency ?? "USD"))],
                        note: "OpenAI не отдаёт остаток баланса, только расход.", fetchedAt: context.now)
    }
}
