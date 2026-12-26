import Foundation

// Token Plan is sold in two shops with separate sign-ins: Qwen Cloud and Alibaba Cloud
// Model Studio. Each shop has a command line program that prints the limits.

enum QwenTokenPlan {
    static let command = Command(name: "QwenCloud CLI", tool: "qwencloud",
                                 arguments: ["subscription", "tokenplan", "status", "--edition", "individual", "--format", "json"],
                                 install: URL(web: "https://docs.qwencloud.com/token-plan/overview"), signIn: "qwencloud auth login")

    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        try parse(try JSON(data: Data(try context.requireSecret().utf8)), now: context.now)
    }

    static func parse(_ json: JSON, now: Date) throws -> Snapshot {
        let plan = json["individual"]
        switch plan["status"].string {
        case "active": break
        case "not_subscribed": throw FetchError.nothingToShow("На этом аккаунте нет Token Plan")
        default: throw FetchError.badFormat("QwenCloud не сообщил состояние подписки")
        }
        var windows: [LimitWindow] = []
        if let used = plan["weeklyCredits"]["usedPct"].double {
            windows.append(.weekly(used: used / 100, resetsAt: plan["weeklyCredits"]["resetTime"].date))
        }
        if let used = plan["monthlyCredits"]["usedPct"].double {
            windows.append(.monthly(used: used / 100, resetsAt: plan["monthlyCredits"]["resetTime"].date))
        }
        guard !windows.isEmpty else { throw FetchError.badFormat("нет лимитов Token Plan") }
        return Snapshot(plan: plan["specCode"].string?.planName, windows: windows, fetchedAt: now)
    }
}

enum AlibabaPlan {
    private static let install: StaticString = "https://help.aliyun.com/zh/model-studio/bailian-cli"

    static let tokenPlan = Command(name: "Bailian CLI", tool: "bl", arguments: ["usage", "token-plan", "--output", "json"],
                                   install: URL(web: install), signIn: "bl auth login --oauth --console-site international")
    static let codingPlan = Command(name: "Bailian CLI", tool: "bl", arguments: ["usage", "coding-plan", "--output", "json"],
                                    install: URL(web: install), signIn: "bl auth login --oauth --console-site international")

    static func fetchTokenPlan(_ context: FetchContext) async throws -> Snapshot {
        try parseTokenPlan(try JSON(data: Data(try context.requireSecret().utf8)), now: context.now)
    }

    static func fetchCodingPlan(_ context: FetchContext) async throws -> Snapshot {
        try parseCodingPlan(try JSON(data: Data(try context.requireSecret().utf8)), now: context.now)
    }

    static func parseTokenPlan(_ json: JSON, now: Date) throws -> Snapshot {
        if json["hasQuotaData"].bool == false { throw FetchError.nothingToShow("На этом аккаунте нет Token Plan") }
        // The shares run from 0 to 1. A window that is missing is a limit that does not exist.
        var windows: [LimitWindow] = []
        if let used = json["per5HourPercentage"].double { windows.append(.session(used: used, resetsAt: json["per5HourResetTime"].date)) }
        if let used = json["per1WeekPercentage"].double { windows.append(.weekly(used: used, resetsAt: json["per1WeekResetTime"].date)) }
        if let used = json["per1MonthPercentage"].double { windows.append(.monthly(used: used, resetsAt: json["per1MonthResetTime"].date)) }
        guard !windows.isEmpty else { throw FetchError.badFormat("нет лимитов Token Plan") }
        return Snapshot(windows: windows, fetchedAt: now)
    }

    static func parseCodingPlan(_ json: JSON, now: Date) throws -> Snapshot {
        let windows = [("per5Hour", LimitWindow.Kind.session, "5 часов"), ("perWeek", .weekly, "Неделя"), ("perBillMonth", .monthly, "Месяц")]
            .compactMap { field, kind, title -> LimitWindow? in
                let quota = json[field]
                guard let used = quota["usedQuota"].double, let limit = quota["totalQuota"].double, limit > 0 else { return nil }
                return LimitWindow(id: field, kind: kind, title: title, usedFraction: used / limit, used: used, limit: limit,
                                   unit: .requests, resetsAt: quota["resetTime"].date)
            }
        guard !windows.isEmpty else { throw FetchError.nothingToShow("На этом аккаунте нет Coding Plan") }
        return Snapshot(plan: json["instanceType"].string?.planName, windows: windows, fetchedAt: now)
    }
}
