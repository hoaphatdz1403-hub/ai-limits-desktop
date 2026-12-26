import Foundation

/// Nous Portal, read with the sign-in that Hermes Agent keeps on this Mac.
enum Nous {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let token = try token(in: try JSON(data: Data(try context.requireSecret().utf8)), now: context.now)
        let answer = try await context.get(URL(web: "https://portal.nousresearch.com/api/oauth/account"), bearer: token).checked().json()
        return try parse(answer, now: context.now)
    }

    /// The token is only read. Renewing it here would sign Hermes out, because every
    /// renewal token of Nous works once. Hermes keeps a file for each of its profiles,
    /// and the freshest token among them is the one that works.
    static func token(in files: JSON, now: Date) throws -> String {
        let places = files.array
            .flatMap { file in [file["providers"]["nous"]] + file["credential_pool"]["nous"].array + [file] }
            .sorted { ($0["expires_at"].date ?? .distantPast) > ($1["expires_at"].date ?? .distantPast) }
        var hasExpired = false
        for place in places {
            guard let token = place["access_token"].string else { continue }
            guard token.utf8.count <= 16384, token.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { continue }
            if !place["expires_at"].isNull, (place["expires_at"].date ?? .distantPast) <= now.addingTimeInterval(60) {
                hasExpired = true
                continue
            }
            return token
        }
        if hasExpired { throw FetchError.forbidden("Вход Hermes устарел. Откройте Hermes, он обновит его сам.") }
        throw FetchError.notSignedIn
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        if json["error"].string != nil { throw FetchError.badFormat("Nous сообщил об ошибке") }
        let subscription = json["subscription"]
        var windows: [LimitWindow] = []
        for gauge in json["usage_window"]["gauges"].array {
            guard let id = gauge["id"].string, let used = gauge["used_bp"].double, (0...10_000).contains(used),
                  !windows.contains(where: { $0.id == id }) else { continue }
            let reset = gauge["resets_at_ms"].date
            let share = used / 10_000
            switch id {
            case "day": windows.append(LimitWindow(id: id, kind: .daily, title: "День", usedFraction: share, resetsAt: reset))
            case "week": windows.append(.weekly(id: id, used: share, resetsAt: reset))
            case "month": windows.append(.monthly(id: id, used: share, resetsAt: reset))
            case "top_tier": windows.append(LimitWindow(id: id, kind: .monthly, title: "Большие модели", usedFraction: share, resetsAt: reset, isSide: true))
            default: windows.append(LimitWindow(id: id, kind: .other, title: gauge["label"].string ?? id, usedFraction: share, resetsAt: reset))
            }
        }
        // The older plans grant dollars for a month instead of percentages.
        if windows.isEmpty, let grant = subscription["monthly_credits"].double, grant > 0,
           let left = subscription["credits_remaining"].double {
            windows.append(LimitWindow(id: "month", kind: .monthly, title: "Месяц", usedFraction: (grant - left) / grant,
                                       used: grant - left, limit: grant, unit: .money("USD"),
                                       resetsAt: subscription["current_period_end"].date))
        }
        var balances: [Balance] = []
        let topUp = json["purchased_credits_remaining"].double ?? json["paid_service_access"]["purchased_credits_remaining"].double
        if let topUp, topUp > 0 || windows.isEmpty {
            balances.append(Balance(id: "topup", title: "Пополнение", amount: topUp, unit: .money("USD")))
        }
        return Snapshot(plan: subscription["plan"].string?.planName, windows: windows, balances: balances, fetchedAt: now)
    }
}
