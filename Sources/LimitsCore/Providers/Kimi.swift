import Foundation

/// The Kimi subscription, read with a key from the Kimi Code console.
enum Kimi {
    static func fetch(_ context: FetchContext, host: String) async throws -> Snapshot {
        let key = try context.requireSecret()
        guard let url = URL(string: "https://\(host)/coding/v1/usages") else { throw FetchError.offline }
        let response = try await context.get(url, bearer: key)
        if response.status == 404 { throw FetchError.forbidden("Это не ключ Kimi Code. Создайте ключ в консоли Kimi Code.") }
        return try parse(try response.checked().json(), now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        var windows: [LimitWindow] = []
        let usages = json["usages"]
        func ratio(_ field: String) -> (used: Double, reset: Date?)? {
            usages[field]["used_ratio"].double.map { ($0, usages[field]["reset_time"].date) }
        }
        if let session = ratio("limit_5h") { windows.append(.session(used: session.used, resetsAt: session.reset)) }
        if let week = ratio("limit_7d") { windows.append(.weekly(used: week.used, resetsAt: week.reset)) }
        if let month = ratio("limit_month_total") { windows.append(.monthly(used: month.used, resetsAt: month.reset)) }

        // The older shape counts requests. Both can come at once and disagree; the fuller one is
        // what stops the person, so it wins.
        for limit in json["limits"].array {
            let size = limit["window"]["duration"].double ?? 0
            let unit: Double = switch limit["window"]["timeUnit"].string {
            case "TIME_UNIT_HOUR": 3600
            case "TIME_UNIT_DAY": 86400
            default: 60
            }
            guard size > 0, let used = share(limit["detail"]) else { continue }
            merge(.lasting(size * unit, id: "5h", used: used, resetsAt: reset(limit["detail"])), into: &windows)
        }
        if let used = share(json["usage"]) { merge(.weekly(used: used, resetsAt: reset(json["usage"])), into: &windows) }

        guard !windows.isEmpty else { throw FetchError.nothingToShow("Kimi не прислал лимитов этого ключа") }

        var balances: [Balance] = []
        let wallet = json["boosterWallet"]
        if wallet["balance"]["type"].string == "BOOSTER", let left = wallet["balance"]["amountLeft"].double, left > 0 {
            let currency = wallet["monthlyChargeLimit"]["currency"].string ?? wallet["monthlyUsed"]["currency"].string ?? "USD"
            // The amount comes in millionths of a cent.
            balances.append(Balance(id: "extra", title: "Дополнительно", amount: left / 1_000_000 / 100, unit: .money(currency)))
        }
        return Snapshot(plan: plan(json), windows: windows, balances: balances, fetchedAt: now)
    }

    private static func merge(_ window: LimitWindow, into windows: inout [LimitWindow]) {
        guard let index = windows.firstIndex(where: { $0.kind == window.kind }) else { return windows.append(window) }
        if window.usedFraction > windows[index].usedFraction { windows[index] = window }
    }

    private static func share(_ detail: JSON) -> Double? {
        guard let limit = detail["limit"].double, limit > 0 else { return nil }
        if let used = detail["used"].double { return used / limit }
        return detail["remaining"].double.map { (limit - $0) / limit }
    }

    private static func reset(_ detail: JSON) -> Date? { detail.first("resetTime", "reset_time", "resetAt", "reset_at").date }

    private static func plan(_ json: JSON) -> String? {
        switch json["user"]["membership"]["level"].string {
        case "LEVEL_FREE": return "Adagio"
        case "LEVEL_TRIAL": return "Andante"
        case "LEVEL_BASIC": return "Moderato"
        case "LEVEL_INTERMEDIATE": return "Allegretto"
        case "LEVEL_ADVANCED": return "Allegro"
        default: return nil
        }
    }
}
