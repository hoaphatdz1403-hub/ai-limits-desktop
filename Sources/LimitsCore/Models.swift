import Foundation

/// One limit that fills up and then resets: a 5-hour window, a week, a month.
public struct LimitWindow: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case session, daily, weekly, monthly, other

        var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    }

    public var id: String
    public var kind: Kind
    public var title: String
    /// Share of the limit that is used, from 0 to 1.
    public var usedFraction: Double
    public var used: Double?
    public var limit: Double?
    public var unit: Unit
    public var resetsAt: Date?
    /// A limit on one model or on paid extras. The person can go on working without it,
    /// so it does not speak for the whole account.
    public var isSide: Bool
    /// The limit has reset since the service was last asked, so what is left is not known.
    public var isOutdated = false

    public init(id: String, kind: Kind, title: String, usedFraction: Double, used: Double? = nil, limit: Double? = nil,
                unit: Unit = .percent, resetsAt: Date? = nil, isSide: Bool = false) {
        self.id = id
        self.kind = kind
        self.title = title
        self.usedFraction = min(max(usedFraction.isFinite ? usedFraction : 0, 0), 1)
        self.used = used
        self.limit = limit
        self.unit = unit
        self.resetsAt = resetsAt
        self.isSide = isSide
    }

    public var remainingFraction: Double { 1 - usedFraction }
    public var level: Level { Level(remaining: remainingFraction) }
}

public enum Unit: Codable, Sendable, Equatable {
    case percent
    case money(String)
    case credits
    case characters
    case tokens
    case requests
}

/// Money or credits that are spent down and do not come back by themselves.
public struct Balance: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var amount: Double
    public var unit: Unit

    public init(id: String, title: String, amount: Double, unit: Unit) {
        self.id = id
        self.title = title
        self.amount = amount
        self.unit = unit
    }
}

/// A figure without a limit, such as what was spent this month.
public struct Figure: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var amount: Double
    public var unit: Unit

    public init(id: String, title: String, amount: Double, unit: Unit) {
        self.id = id
        self.title = title
        self.amount = amount
        self.unit = unit
    }
}

/// Everything that one account answered at one moment.
public struct Snapshot: Codable, Sendable, Equatable {
    public var plan: String?
    public var windows: [LimitWindow]
    public var balances: [Balance]
    public var figures: [Figure]
    /// Something the person should know about these figures.
    public var note: String?
    public var fetchedAt: Date

    public init(plan: String? = nil, windows: [LimitWindow] = [], balances: [Balance] = [],
                figures: [Figure] = [], note: String? = nil, fetchedAt: Date) {
        self.plan = plan
        self.windows = windows.sorted { ($0.isSide ? 1 : 0, $0.kind.order) < ($1.isSide ? 1 : 0, $1.kind.order) }
        self.balances = balances
        self.figures = figures
        self.note = note
        self.fetchedAt = fetchedAt
    }

    public var isEmpty: Bool { windows.isEmpty && balances.isEmpty && figures.isEmpty }

    /// The figures as they stand at `now`. A limit whose reset time has passed may have been
    /// used again elsewhere, so the app says that it does not know instead of showing it as full.
    public func current(at now: Date) -> Snapshot {
        var copy = self
        for index in copy.windows.indices {
            if let reset = windows[index].resetsAt, reset <= now { copy.windows[index].isOutdated = true }
        }
        return copy
    }

    /// The limit that will stop the person first.
    public var tightest: LimitWindow? {
        let known = windows.filter { !$0.isOutdated }
        let main = known.filter { !$0.isSide }
        return (main.isEmpty ? known : main).min { $0.remainingFraction < $1.remainingFraction }
    }
}

public enum Level: Int, Sendable, Comparable {
    case empty, low, medium, high

    public init(remaining: Double) {
        switch remaining {
        case ..<0.005: self = .empty
        case ..<0.1: self = .low
        case ..<0.3: self = .medium
        default: self = .high
        }
    }

    public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
}

public enum FetchError: Error, Sendable, Equatable {
    /// The sign-in is missing or has expired.
    case notSignedIn
    /// The site wants the person to prove that they are not a robot, which only they can do.
    case robotCheck
    /// The key works but may not read usage.
    case forbidden(String)
    case rateLimited(until: Date?)
    case http(Int)
    case badFormat(String)
    /// The service answered, but this account has no limits to show.
    case nothingToShow(String)
    /// Something on this Mac has to be unlocked first. The app does not ask again by
    /// itself, because every attempt would show a password question.
    case locked(String)
    case offline

    public var message: String {
        switch self {
        case .notSignedIn: return "Нужно войти заново"
        case .robotCheck: return "Сайт просит подтвердить, что вы не робот. Откройте вход ещё раз."
        case .forbidden(let why): return why
        case .rateLimited: return "Сервис просит подождать, обновлю позже"
        case .http(let code): return "Сервис ответил ошибкой \(code)"
        case .badFormat(let what): return "Сервис изменил ответ: \(what)"
        case .nothingToShow(let why): return why
        case .locked(let why): return why
        case .offline: return "Нет связи с сервисом"
        }
    }

    /// True when opening the sign-in again helps.
    public var wantsSignIn: Bool { self == .notSignedIn || self == .robotCheck }

    /// The same for a person who looks at an account that has worked before.
    public func message(for connector: Connector?) -> String {
        guard self == .notSignedIn, let connector else { return message }
        switch connector.kind {
        case .key: return "Сервис больше не принимает ключ"
        case .program(let name, _): return "Откройте \(name) и войдите заново"
        case .command(let command): return "Войдите в \(command.name) заново"
        case .web, .claudeStatusLine, .manual: return message
        }
    }
}
