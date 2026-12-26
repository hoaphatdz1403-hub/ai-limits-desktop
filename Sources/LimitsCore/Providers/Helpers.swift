import Foundation

extension FetchContext {
    static let agent = "AI-Limits/1.1 (macOS)"

    func get(_ url: URL, bearer: String? = nil, headers: [String: String] = [:]) async throws -> HTTPResponse {
        var all = ["Accept": "application/json", "User-Agent": Self.agent]
        if let bearer { all["Authorization"] = "Bearer \(bearer)" }
        all.merge(headers) { $1 }
        return try await http.send(HTTPRequest("GET", url, headers: all))
    }
}

extension HTTPResponse {
    /// For requests made from a signed-in page. A refusal there means that nobody is signed in.
    func signedIn() throws -> HTTPResponse {
        if headers["cf-mitigated"] == "challenge" { throw FetchError.robotCheck }
        if status == 403 { throw FetchError.notSignedIn }
        let answer = try checked()
        // A signed-out site often answers a data request with its sign-in page.
        if answer.headers["content-type"]?.contains("text/html") == true { throw FetchError.notSignedIn }
        return answer
    }
}

extension LimitWindow {
    static func session(id: String = "5h", title: String = "5 часов", used: Double, resetsAt: Date?) -> LimitWindow {
        LimitWindow(id: id, kind: .session, title: title, usedFraction: used, resetsAt: resetsAt)
    }

    static func weekly(id: String = "week", title: String = "Неделя", used: Double, resetsAt: Date?) -> LimitWindow {
        LimitWindow(id: id, kind: .weekly, title: title, usedFraction: used, resetsAt: resetsAt)
    }

    static func monthly(id: String = "month", title: String = "Месяц", used: Double, resetsAt: Date?) -> LimitWindow {
        LimitWindow(id: id, kind: .monthly, title: title, usedFraction: used, resetsAt: resetsAt)
    }

    /// Names a window by its length, for services that send a length instead of a name.
    /// The suffix is the model or feature that the window is for.
    static func lasting(_ seconds: Double, id: String, suffix: String? = nil, used: Double, resetsAt: Date?) -> LimitWindow {
        guard seconds.isFinite, seconds > 0, seconds <= 366 * 86400 else {
            return LimitWindow(id: id, kind: .other, title: suffix ?? "Период", usedFraction: used, resetsAt: resetsAt, isSide: suffix != nil)
        }
        let hours = seconds / 3600
        let kind: Kind, name: String
        switch hours {
        case ..<23.5:
            kind = .session
            name = hours < 1 ? "\(Int((seconds / 60).rounded())) мин" : "\(Int(hours.rounded())) \(Plural.hours(Int(hours.rounded())))"
        case ..<25: kind = .daily; name = "День"
        case 167..<169: kind = .weekly; name = "Неделя"
        case 671..<745: kind = .monthly; name = "Месяц"
        default: kind = .other; name = "\(Int((hours / 24).rounded())) дн"
        }
        return LimitWindow(id: id, kind: kind, title: [name, suffix].compactMap { $0 }.joined(separator: " · "),
                           usedFraction: used, resetsAt: resetsAt, isSide: suffix != nil)
    }
}

enum Plural {
    static func hours(_ count: Int) -> String {
        switch (count % 100, count % 10) {
        case (11...14, _): return "часов"
        case (_, 1): return "час"
        case (_, 2...4): return "часа"
        default: return "часов"
        }
    }
}

/// The next moments at which UTC-based limits reset.
enum UTC {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func nextDay(after now: Date) -> Date? {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
    }

    static func nextWeek(after now: Date) -> Date? { calendar.dateInterval(of: .weekOfYear, for: now)?.end }
    static func nextMonth(after now: Date) -> Date? { calendar.dateInterval(of: .month, for: now)?.end }
}

extension String {
    /// "claude_max" and "PRO" both read better as "Claude max" and "Pro".
    var planName: String {
        let words = replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let lowered = words == words.uppercased() ? words.lowercased() : words
        return lowered.prefix(1).uppercased() + lowered.dropFirst()
    }
}
