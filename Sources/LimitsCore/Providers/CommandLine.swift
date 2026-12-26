import Foundation

// Services whose own programs print the limits. The app never touches their sign-ins.

/// Grok, Grok Build and the X subscription share one weekly limit.
enum Grok {
    static let command = Command(name: "Grok Build", tool: "grok", arguments: ["usage", "--json"],
                                 check: .version(atLeast: [2, 0]),
                                 install: URL(web: "https://docs.grok.com/build"), signIn: "grok login")

    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let text = try context.requireSecret()
        guard let json = try? JSON(data: Data(text.utf8)) else {
            if text.contains("managed by your team") { throw FetchError.nothingToShow("Лимитами этого аккаунта управляет команда") }
            throw FetchError.notSignedIn
        }
        return try parse(json, now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        switch json["status"].string {
        case "ok": break
        case "managedByTeam": throw FetchError.nothingToShow("Лимитами этого аккаунта управляет команда")
        case "apiKey", "modelEndpoint", "selfMetered": throw FetchError.nothingToShow("Grok работает по ключу API, у него нет недельного лимита")
        default: throw FetchError.badFormat("Grok не прислал лимит")
        }
        guard let used = json["usedPercent"].double else { throw FetchError.badFormat("Grok не прислал процент") }
        let reset = json["resetsAt"].date
        let window: LimitWindow = json["period"].string == "monthly"
            ? .monthly(used: used / 100, resetsAt: reset) : .weekly(used: used / 100, resetsAt: reset)
        var windows = [window]
        var figures: [Figure] = []
        let extra = json["payAsYouGo"]
        if let spent = extra["usedCents"].double {
            if let limit = extra["limitCents"].double, limit > 0 {
                windows.append(LimitWindow(id: "extra", kind: .monthly, title: "Сверх лимита", usedFraction: spent / limit,
                                           used: spent / 100, limit: limit / 100, unit: .money("USD"), isSide: true))
            } else if spent > 0 {
                figures.append(Figure(id: "extra", title: "Потрачено сверх лимита", amount: spent / 100, unit: .money("USD")))
            }
        }
        return Snapshot(plan: json["plan"].string?.planName, windows: windows, figures: figures, fetchedAt: now)
    }
}

/// Meta's Muse Code.
enum MuseCode {
    static let command = Command(name: "Muse Code", tool: "muse", arguments: ["usage", "--json"],
                                 environment: ["MUSE_NO_AUTO_UPDATE": "1", "MUSE_LOGIN": "0", "NO_COLOR": "1"],
                                 check: .help(contains: "usage"),
                                 install: URL(web: "https://dev.meta.ai/products/muse-code"), signIn: "muse login")

    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        try parse(try JSON(data: Data(try context.requireSecret().utf8)), now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        let allowance = json["allowance"]
        if allowance.isNull {
            if json["reason"].string == "not_logged_in" { throw FetchError.notSignedIn }
            throw FetchError.nothingToShow("Muse Code пока не сообщил о лимитах")
        }
        var windows: [LimitWindow] = []
        let session = allowance["window"], week = allowance["weekly"]
        if let used = session["usedPercent"].double {
            windows.append(.lasting((session["windowDurationMins"].double ?? 300) * 60, id: "session", used: used / 100, resetsAt: session["resetsAtMs"].date))
        }
        if let used = week["usedPercent"].double {
            windows.append(.weekly(used: used / 100, resetsAt: week["resetsAtMs"].date))
        }
        return Snapshot(plan: allowance["tier"].string, windows: windows, fetchedAt: allowance["asOfMs"].date ?? now)
    }
}

/// Google's Antigravity, which carries the Gemini limits of the paid Google AI plans.
enum Antigravity {
    static let command = Command(name: "Antigravity CLI", tool: "agy", arguments: ["usage", "--json"],
                                 environment: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true", "NO_COLOR": "1"],
                                 check: .version(atLeast: [1, 5, 22]),
                                 install: URL(web: "https://antigravity.google/docs/cli"), signIn: "agy login")

    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        try parse(try JSON(data: Data(try context.requireSecret().utf8)), now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        let data = json["command"]["data"]
        let groups = data["groups"].array.isEmpty ? json["groups"].array : data["groups"].array
        if groups.isEmpty {
            // Google does not describe the errors, so the text names both causes.
            throw FetchError.nothingToShow("Antigravity не сообщил лимиты. Если вы ещё не вошли в него, выполните в Терминале «\(command.signIn)».")
        }
        var windows: [LimitWindow] = []
        for group in groups {
            let name = group.first("name", "displayName").string ?? ""
            let isGemini = name.lowercased().contains("gemini")
            for bucket in group["buckets"].array where bucket["disabled"].bool != true {
                guard let left = bucket.first("remaining_fraction", "remainingFraction").double else { continue }
                let id = bucket.first("id", "bucketId").string ?? "\(name).\(windows.count)"
                let reset = bucket.first("reset_time", "resetTime").date.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
                // The person asked about Gemini, so its own limits carry no extra name.
                let suffix = isGemini ? nil : name.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
                let isWeek = bucket["window"].string == "weekly"
                windows.append(.lasting(isWeek ? 604_800 : 18_000, id: id, suffix: suffix, used: 1 - left, resetsAt: reset))
            }
        }
        if windows.isEmpty { throw FetchError.nothingToShow("Antigravity пока не сообщил о лимитах") }
        return Snapshot(windows: windows, fetchedAt: now)
    }
}
