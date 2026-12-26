import Foundation
import LimitsCore
import Observation
import ServiceManagement

/// The list of accounts and the last figures, without any secrets.
struct Storage {
    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("AI Limits Desktop", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return folder
    }()

    private var accountsFile: URL { Self.folder.appendingPathComponent("accounts.json") }
    private var snapshotsFile: URL { Self.folder.appendingPathComponent("last-figures.json") }

    /// `isWhole` is false when a part of the list could not be read. Nothing may be deleted
    /// on the word of such a list, and a copy of the file stays.
    func loadAccounts() -> (accounts: [Account], isWhole: Bool) {
        guard FileManager.default.fileExists(atPath: accountsFile.path) else { return ([], true) }
        guard let data = try? Data(contentsOf: accountsFile) else { return ([], false) }
        let list = Account.list(from: data)
        if !list.isWhole { try? data.write(to: Self.folder.appendingPathComponent("accounts-unreadable.json"), options: .atomic) }
        return list
    }

    func save(_ accounts: [Account]) throws {
        do {
            let data = try JSONEncoder().encode(accounts)
            try data.write(to: accountsFile, options: .atomic)
        } catch {
            throw FetchError.forbidden("Не удалось сохранить аккаунты. Проверьте место на диске и доступ к папке приложения.")
        }
    }

    func loadSnapshots() -> [UUID: Snapshot] {
        let saved: [String: Snapshot] = load(snapshotsFile) ?? [:]
        return Dictionary(saved.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } },
                          uniquingKeysWith: { $0.fetchedAt >= $1.fetchedAt ? $0 : $1 })
    }

    func save(_ snapshots: [UUID: Snapshot]) {
        write(Dictionary(uniqueKeysWithValues: snapshots.map { ($0.key.uuidString, $0.value) }), to: snapshotsFile)
    }

    private func load<Value: Decodable>(_ file: URL) -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, to file: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

@MainActor
@Observable
final class AppSettings {
    var showsPercent: Bool { didSet { defaults?.set(showsPercent, forKey: "showsPercent") } }
    var refreshMinutes: Int { didSet { defaults?.set(refreshMinutes, forKey: "refreshMinutes") } }
    var notifies: Bool { didSet { defaults?.set(notifies, forKey: "notifies") } }
    /// Nil shows the tightest limit of all accounts.
    var menuBarAccount: UUID? { didSet { defaults?.set(menuBarAccount?.uuidString, forKey: "menuBarAccount") } }

    @ObservationIgnored private let defaults: UserDefaults?

    init(demo: Bool = false) {
        if demo {
            defaults = nil
            showsPercent = true
            refreshMinutes = 5
            notifies = true
            menuBarAccount = nil
            return
        }
        let defaults = UserDefaults.standard
        self.defaults = defaults
        defaults.register(defaults: ["showsPercent": true, "refreshMinutes": 5, "notifies": true])
        showsPercent = defaults.bool(forKey: "showsPercent")
        refreshMinutes = max(defaults.integer(forKey: "refreshMinutes"), 1)
        notifies = defaults.bool(forKey: "notifies")
        menuBarAccount = defaults.string(forKey: "menuBarAccount").flatMap(UUID.init(uuidString:))
    }

    var opensAtLogin: Bool { defaults != nil && SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) throws {
        guard defaults != nil else { return }
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
