import AppKit
import LimitsCore
import Observation

/// What the app knows about one account right now.
struct AccountState {
    var snapshot: Snapshot?
    var error: FetchError?
    var isLoading = false
    /// The service asked not to be called before this time.
    var pausedUntil: Date?
}

@MainActor
@Observable
final class AppModel {
    private(set) var accounts: [Account] = []
    private(set) var states: [UUID: AccountState] = [:]
    private(set) var isRefreshing = false
    /// Moves once a minute so that the countdowns stay right while the panel is open.
    private(set) var now = Date()
    /// Why the last removal did not work. The settings show it once.
    var removalProblem: String?
    /// The account whose connection the settings should offer to renew.
    var reconnecting: Account?

    let settings: AppSettings
    @ObservationIgnored private let files = Storage()
    @ObservationIgnored private let http = URLSessionClient()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private let alerts = LowLimitAlerts()
    @ObservationIgnored private var pages: [UUID: WebPage] = [:]
    @ObservationIgnored private var knowsEveryAccount = false
    /// Counts the times that an account was connected anew. An answer to an older connection is dropped.
    @ObservationIgnored private var connections: [UUID: Int] = [:]
    @ObservationIgnored let isDemo: Bool

    init(settings: AppSettings, demo: Bool = false) {
        self.settings = settings
        isDemo = demo
        if demo {
            (accounts, states) = Demo.content(now: now)
            return
        }
        let stored = files.loadAccounts()
        accounts = stored.accounts.filter { Catalog.service($0.serviceID)?.connector($0.connectorID) != nil }
        knowsEveryAccount = stored.isWhole && accounts.count == stored.accounts.count
        if !knowsEveryAccount { removalProblem = Self.damagedList }
        let saved = files.loadSnapshots()
        for account in accounts { states[account.id] = AccountState(snapshot: saved[account.id]) }
    }

    // MARK: Refreshing

    func start() {
        guard !isDemo else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let known = knowsEveryAccount ? Set(accounts.map(\.id)) : nil
        Task {
            if let known { await WebPage.forgetAll(except: known) }
            await refresh()
        }
    }

    private func tick() {
        now = Date()
        if now.timeIntervalSince(lastRefresh) >= Double(settings.refreshMinutes) * 60 {
            Task { await refresh() }
        }
    }

    /// Opening the panel asks for new figures only when the shown ones are over a minute old.
    func panelOpened() {
        now = Date()
        if now.timeIntervalSince(lastRefresh) > 60 { Task { await refresh() } }
    }

    func refresh(byHand: Bool = false) async {
        guard !isDemo, !isRefreshing, !accounts.isEmpty else { return }
        isRefreshing = true
        lastRefresh = Date()
        // Three at a time: every web account loads a page of its own.
        var waiting = accounts[...]
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                guard let account = waiting.popFirst() else { break }
                group.addTask { await self.refresh(account, byHand: byHand) }
            }
            while await group.next() != nil {
                if let account = waiting.popFirst() { group.addTask { await self.refresh(account, byHand: byHand) } }
            }
        }
        isRefreshing = false
        now = Date()
    }

    private func refresh(_ account: Account, byHand: Bool) async {
        // The person may have removed the account while it waited for its turn.
        guard accounts.contains(where: { $0.id == account.id }), let connector = Catalog.service(account.serviceID)?.connector(account.connectorID) else { return }
        if let pause = states[account.id]?.pausedUntil, pause > Date() { return }
        if case .locked = states[account.id]?.error, !byHand { return }
        states[account.id, default: AccountState()].isLoading = true
        let connection = connections[account.id]

        var fetched: Snapshot?
        var failure: FetchError?
        do {
            let snapshot = try await fetch(connector, account: account.id)
            if snapshot.isEmpty { throw FetchError.nothingToShow("Сервис не показал лимитов этого аккаунта") }
            fetched = snapshot
        } catch let error as FetchError {
            failure = error
        } catch {
            failure = .offline
        }

        // The person may have removed the account or signed in again while the request ran.
        guard accounts.contains(where: { $0.id == account.id }), connections[account.id] == connection else { return }
        var state = states[account.id] ?? AccountState()
        state.isLoading = false
        state.error = failure
        state.pausedUntil = nil
        if let fetched {
            alerts.check(account: account, old: state.snapshot, new: fetched, enabled: settings.notifies)
            state.snapshot = fetched
        }
        if case .rateLimited(let until) = failure {
            state.pausedUntil = until ?? Date().addingTimeInterval(15 * 60)
        }
        states[account.id] = state
        if fetched != nil { saveSnapshots() }
    }

    private func fetch(_ connector: Connector, account: UUID) async throws -> Snapshot {
        switch connector.kind {
        case .key:
            return try await connector.fetch(FetchContext(http: http, secret: try await Keychain.read(account)))
        case .command(let command):
            return try await connector.fetch(FetchContext(http: http, secret: try await CommandRunner.output(of: command)))
        case .claudeStatusLine:
            return try await connector.fetch(FetchContext(http: http, secret: ClaudeBridge.reported()))
        case .manual:
            guard let entry = accounts.first(where: { $0.id == account })?.manual else { throw FetchError.notSignedIn }
            return entry.snapshot(now: Date())
        case .program(_, let paths):
            let secret = ProgramCredentials.read(files: paths)
            return try await connector.fetch(FetchContext(http: http, secret: secret))
        case .web(_, let origin):
            let page = WebPage(account: account)
            pages[account] = page
            defer {
                page.stop()
                if pages[account] === page { pages[account] = nil }
            }
            try await page.open(origin)
            return try await connector.fetch(FetchContext(http: page))
        }
    }

    // MARK: Accounts

    private static let damagedList = "Не удалось прочитать все аккаунты. Изменения заблокированы, чтобы сохранить исходный список. Проверьте accounts.json в папке приложения."

    private func checkWritable() throws {
        guard !isDemo else { throw CancellationError() }
        guard knowsEveryAccount else { throw FetchError.forbidden(Self.damagedList) }
    }

    private func commit(_ next: [Account]) throws {
        try checkWritable()
        try files.save(next)
        accounts = next
    }

    private func updateAccount(_ service: Service, _ connector: Connector, _ id: UUID, manual: ManualLimit? = nil) throws {
        var next = accounts
        if let index = next.firstIndex(where: { $0.id == id }) {
            next[index].connectorID = connector.id
            next[index].manual = manual
        } else {
            next.append(Account(id: id, serviceID: service.id, connectorID: connector.id, manual: manual))
        }
        try commit(next)
        connections[id, default: 0] += 1
    }

    private func change(_ work: () throws -> Void) {
        do { try work() }
        catch { removalProblem = (error as? FetchError)?.message ?? error.localizedDescription }
    }

    /// Tries a connection before it is saved, so a wrong key is reported at once.
    func connect(service: Service, connector: Connector, secret: String?, id: UUID = UUID()) async throws {
        // A key that replaces a working one is put back if the new one fails.
        try checkWritable()
        let earlier = secret == nil ? nil : try await Keychain.read(id)
        do {
            if let secret { try await Keychain.save(secret, for: id) }
            let snapshot = try await fetch(connector, account: id)
            // The person may have pressed "Cancel" in the meantime.
            try Task.checkCancellation()
            if snapshot.isEmpty { throw FetchError.nothingToShow("Сервис не показал лимитов этого аккаунта") }
            try updateAccount(service, connector, id)
            states[id] = AccountState(snapshot: snapshot)
            saveSnapshots()
        } catch {
            if let earlier { try? await Keychain.save(earlier, for: id) } else if secret != nil { await Keychain.delete(id) }
            throw error
        }
    }

    /// Claude Code reports its limits only while it is in use, so the account is added
    /// at once and fills in later.
    func connectClaude(service: Service, connector: Connector, id: UUID = UUID()) async throws {
        try checkWritable()
        let alreadyInstalled = accounts.contains(where: usesClaudeBridge)
        try ClaudeBridge.install()
        do { try updateAccount(service, connector, id) }
        catch {
            if !alreadyInstalled { try? ClaudeBridge.uninstall() }
            throw error
        }
        if let account = accounts.first(where: { $0.id == id }) { await refresh(account, byHand: true) }
    }

    func keepByHand(service: Service, connector: Connector, entry: ManualLimit, id: UUID = UUID()) throws {
        try updateAccount(service, connector, id, manual: entry)
        states[id] = AccountState(snapshot: entry.snapshot(now: Date()))
        saveSnapshots()
    }

    func rename(_ id: UUID, to label: String) {
        guard !isDemo, let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        var next = accounts
        next[index].label = label
        change { try commit(next) }
    }

    func remove(_ id: UUID) {
        guard !isDemo, accounts.contains(where: { $0.id == id }) else { return }
        change {
            try checkWritable()
            let wasLastBridge = accounts.filter(usesClaudeBridge).map(\.id) == [id]
            if wasLastBridge { try ClaudeBridge.uninstall() }
            do { try commit(accounts.filter { $0.id != id }) }
            catch {
                if wasLastBridge { try? ClaudeBridge.install() }
                throw error
            }
            pages[id]?.cancel()
            if settings.menuBarAccount == id { settings.menuBarAccount = nil }
            connections[id] = nil
            states[id] = nil
            saveSnapshots()
            Task {
                if !(await Keychain.delete(id)) {
                    removalProblem = "Связка ключей не разрешила удалить ключ. Проверьте запись AI Limits Desktop."
                }
                await WebPage.forget(account: id)
            }
        }
    }

    private func usesClaudeBridge(_ account: Account) -> Bool {
        guard let connector = Catalog.service(account.serviceID)?.connector(account.connectorID),
              case .claudeStatusLine = connector.kind else { return false }
        return true
    }

    func move(from source: IndexSet, to target: Int) {
        guard !isDemo else { return }
        var next = accounts
        next.move(fromOffsets: source, toOffset: target)
        change { try commit(next) }
    }

    private func saveSnapshots() {
        guard !isDemo, knowsEveryAccount else { return }
        files.save(states.compactMapValues(\.snapshot))
    }

    // MARK: What the menu bar shows

    struct Headline {
        enum Value { case limit(LimitWindow), balance(Balance) }

        var service: Service
        var value: Value
    }

    /// The chosen account's tightest limit, or the tightest of all. A balance speaks only
    /// where there is no limit.
    var headline: Headline? {
        let shown = settings.menuBarAccount.flatMap { id in accounts.first { $0.id == id } }
        let candidates = (shown.map { [$0] } ?? accounts).compactMap { account in
            Catalog.service(account.serviceID).flatMap { service in
                states[account.id]?.snapshot.map { (service: service, snapshot: $0.current(at: now)) }
            }
        }
        let limits = candidates.compactMap { candidate in candidate.snapshot.tightest.map { (candidate.service, $0) } }
        if let (service, window) = limits.min(by: { $0.1.remainingFraction < $1.1.remainingFraction }) {
            return Headline(service: service, value: .limit(window))
        }
        let balances = candidates.compactMap { candidate in candidate.snapshot.balances.first.map { (candidate.service, $0) } }
        return balances.first.map { Headline(service: $0.0, value: .balance($0.1)) }
    }
}
