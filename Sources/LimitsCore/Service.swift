import Foundation

/// A service that the app can show, with the ways to connect to it.
public struct Service: Sendable, Identifiable {
    public enum Group: String, Sendable, CaseIterable {
        case subscription, api

        public var title: String { self == .subscription ? "Подписки" : "Балансы и API" }
    }

    public let id: String
    public let name: String
    public let group: Group
    /// One or two letters for the round badge. The app draws no company logos.
    public let monogram: String
    /// 0xRRGGBB
    public let tint: UInt32
    /// The service's own page about usage, opened from the card.
    public let usagePage: URL?
    public let connectors: [Connector]

    public init(id: String, name: String, group: Group, monogram: String, tint: UInt32,
                usagePage: URL?, connectors: [Connector]) {
        self.id = id
        self.name = name
        self.group = group
        self.monogram = monogram
        self.tint = tint
        self.usagePage = usagePage
        self.connectors = connectors
    }

    public func connector(_ id: String) -> Connector? { connectors.first { $0.id == id } }
}

/// One way to read usage: through a sign-in, a key, or a file that a program on this Mac keeps.
public struct Connector: Sendable, Identifiable {
    public enum Kind: Sendable {
        /// The person signs in on the service's own page, in a window of the app.
        case web(signIn: URL, origin: URL)
        /// The person pastes a key. `page` is where the service hands it out.
        case key(page: URL, hint: String)
        /// The service's own program is signed in on this Mac, and the app only reads its file.
        case program(name: String, files: [String])
        /// The service's own program reports the limits itself.
        case command(Command)
        /// Claude Code hands its limits to a script that the app puts in place.
        case claudeStatusLine
        /// The service shows no figures to anyone, so the person types them in.
        case manual(unit: Unit)
    }

    public let id: String
    public let title: String
    public let kind: Kind
    /// Said next to the sign-in when the service does not document this way of reading usage.
    public let caution: String?
    public let fetch: @Sendable (FetchContext) async throws -> Snapshot

    public init(id: String, title: String, kind: Kind, caution: String? = nil,
                fetch: @escaping @Sendable (FetchContext) async throws -> Snapshot) {
        self.id = id
        self.title = title
        self.kind = kind
        self.caution = caution
        self.fetch = fetch
    }
}

/// How to ask a service's own program for the limits.
public struct Command: Sendable {
    /// One line that is sent to the program, and the text that its answer contains.
    public struct Step: Sendable {
        public let send: String
        public let answer: String?
    }

    public enum Check: Sendable {
        case help(contains: String)
        case version(atLeast: [Int])
    }

    public let name: String
    public let tool: String
    public let arguments: [String]
    public let environment: [String: String]
    /// Asked first. An old version could take the arguments for a question to the model
    /// and spend the very limit that the app wants to show.
    public let check: Check?
    /// Empty for a program that prints its answer and ends.
    public let conversation: [Step]
    public let install: URL
    public let signIn: String

    public init(name: String, tool: String, arguments: [String], environment: [String: String] = [:],
                check: Check? = nil, conversation: [Step] = [], install: URL, signIn: String) {
        self.name = name
        self.tool = tool
        self.arguments = arguments
        self.environment = environment
        self.check = check
        self.conversation = conversation
        self.install = install
        self.signIn = signIn
    }
}

extension Command.Check {
    public var arguments: [String] {
        switch self {
        case .help: return ["--help"]
        case .version: return ["--version"]
        }
    }

    public func passes(_ output: String) -> Bool {
        switch self {
        case .help(let word):
            return output.split(whereSeparator: { $0.isWhitespace || $0 == "," }).contains { $0 == word }
        case .version(let least):
            // The first thing that looks like 1.5.22 is the version.
            let numbers = output.split(whereSeparator: { !$0.isNumber && $0 != "." })
                .map { $0.split(separator: ".").compactMap { Int($0) } }.first { $0.count >= 2 }
            guard let numbers else { return false }
            return !numbers.lexicographicallyPrecedes(least)
        }
    }
}

/// What a connector gets to work with.
public struct FetchContext: Sendable {
    /// For a web connector the requests run inside the signed-in page, so the browser adds
    /// the cookies and the app never handles them.
    public var http: any HTTPClient
    /// The key, the text of the program's credentials file, or what the program printed.
    public var secret: String?
    public var now: Date

    public init(http: any HTTPClient, secret: String? = nil, now: Date = Date()) {
        self.http = http
        self.secret = secret
        self.now = now
    }

    public func requireSecret() throws -> String {
        let trimmed = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { throw FetchError.notSignedIn }
        return trimmed
    }
}

/// One connected account. A service can have several.
public struct Account: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var serviceID: String
    public var connectorID: String
    /// A name that the person gives when there are several accounts of one service.
    public var label: String
    /// Set for a service that the person keeps by hand.
    public var manual: ManualLimit?

    public init(id: UUID = UUID(), serviceID: String, connectorID: String, label: String = "", manual: ManualLimit? = nil) {
        self.id = id
        self.serviceID = serviceID
        self.connectorID = connectorID
        self.label = label
        self.manual = manual
    }

    /// Only the fields that make an account are required, so that a list written by another
    /// version of the app still opens.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        serviceID = try fields.decode(String.self, forKey: .serviceID)
        connectorID = try fields.decode(String.self, forKey: .connectorID)
        label = (try? fields.decodeIfPresent(String.self, forKey: .label)) ?? ""
        manual = try? fields.decodeIfPresent(ManualLimit.self, forKey: .manual)
    }

    /// Reads a saved list. One entry that cannot be read does not take the others with it.
    public static func list(from data: Data) -> (accounts: [Account], isWhole: Bool) {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return ([], false) }
        var seen = Set<UUID>()
        let accounts = entries.compactMap(\.account).filter { seen.insert($0.id).inserted }
        return (accounts, accounts.count == entries.count)
    }

    private struct Entry: Decodable {
        let account: Account?
        init(from decoder: any Decoder) throws { account = try? Account(from: decoder) }
    }
}

/// A limit that the person copies from the service, with the day on which it resets.
public struct ManualLimit: Codable, Sendable, Equatable {
    public enum Period: String, Codable, Sendable, CaseIterable {
        case week, month

        public var title: String { self == .week ? "Неделя" : "Месяц" }
    }

    public var remaining: Double
    public var limit: Double
    public var unit: Unit
    public var period: Period
    public var resetsAt: Date
    public var enteredAt: Date

    public init(remaining: Double, limit: Double, unit: Unit, period: Period, resetsAt: Date, enteredAt: Date) {
        self.remaining = remaining
        self.limit = limit
        self.unit = unit
        self.period = period
        self.resetsAt = resetsAt
        self.enteredAt = enteredAt
    }

    /// After the reset day the limit counts as full, and the next reset is a period later.
    public func snapshot(now: Date) -> Snapshot {
        var reset = resetsAt, periods = 0, isRenewed = false
        while reset <= now {
            // A remainder that was entered after the reset is newer than the reset.
            if reset > enteredAt { isRenewed = true }
            periods += 1
            // Counted from the first date: a month after 31 January is 28 February, but two months after it is 31 March.
            let next = Calendar.current.date(byAdding: period == .week ? .weekOfYear : .month, value: periods, to: resetsAt)
            guard let next, next > reset else { break }
            reset = next
        }
        let left = isRenewed ? limit : remaining
        // The row shows the percentage already. Amounts only add something for credits.
        let hasAmounts = unit != .percent
        let window = LimitWindow(id: "manual", kind: period == .week ? .weekly : .monthly, title: period.title,
                                 usedFraction: limit > 0 ? (limit - left) / limit : 1,
                                 used: hasAmounts ? limit - left : nil, limit: hasAmounts ? limit : nil,
                                 unit: unit, resetsAt: reset)
        return Snapshot(windows: [window], note: isRenewed ? "Лимит обновился. Впишите новый остаток, когда потратите часть." : "Остаток вписан вручную.",
                        fetchedAt: enteredAt)
    }
}

extension URL {
    /// For addresses written in the source, where a typo is a programming error.
    init(web literal: StaticString) {
        self.init(string: "\(literal)")!
    }
}
