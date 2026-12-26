import Foundation
import LimitsCore

/// Puts the status line script in place and takes it out again.
enum ClaudeBridge {
    private static let script = Storage.folder.appendingPathComponent("claude-status.sh")
    private static let previous = Storage.folder.appendingPathComponent("claude-status-previous")
    private static let output = Storage.folder.appendingPathComponent("claude-code.json")

    private static let claude = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    /// Often a link to a file that the person keeps elsewhere. Writing to the link itself would replace it.
    private static var settings: URL { claude.appendingPathComponent("settings.json").resolvingSymlinksInPath() }
    private static let backup = claude.appendingPathComponent("settings.before-ai-limits.json")

    /// What Claude Code reported last.
    static func reported() -> String? { try? String(contentsOf: output, encoding: .utf8) }

    static func install() throws {
        let files = FileManager.default
        guard files.fileExists(atPath: claude.path) else {
            throw FetchError.forbidden("Не нашёл Claude Code на этом Mac. Установите его, войдите и попробуйте снова.")
        }
        try explaining {
            try Claude.script(output: output.path, previousCommandFile: previous.path).write(to: script, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

            let current = files.fileExists(atPath: settings.path) ? try Data(contentsOf: settings) : nil
            let changed = try Claude.install(script: script.path, into: current)
            if let earlier = changed.previous { try earlier.write(to: previous, atomically: true, encoding: .utf8) }
            if let current, !files.fileExists(atPath: backup.path) {
                // The settings can hold keys, so nobody else on this Mac may read the copy.
                _ = files.createFile(atPath: backup.path, contents: current, attributes: [.posixPermissions: 0o600])
            }
            try write(changed.settings)
        }
    }

    /// Fails when the settings cannot be put back. The script stays then, because the settings still name it.
    static func uninstall() throws {
        let files = FileManager.default
        try explaining {
            let earlier = try? String(contentsOf: previous, encoding: .utf8)
            if files.fileExists(atPath: settings.path),
               let restored = try Claude.uninstall(script: script.path, previous: earlier, from: try Data(contentsOf: settings)) {
                try write(restored)
            }
        }
        for file in [script, previous, output] { try? files.removeItem(at: file) }
    }

    private static func write(_ data: Data) throws {
        let files = FileManager.default
        let permissions = (try? files.attributesOfItem(atPath: settings.path))?[.posixPermissions]
        try data.write(to: settings, options: .atomic)
        if let permissions { try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: settings.path) }
    }

    private static func explaining(_ work: () throws -> Void) throws {
        do { try work() } catch let error as FetchError {
            throw error
        } catch {
            throw FetchError.forbidden("Не получилось изменить настройки Claude Code: \(error.localizedDescription)")
        }
    }
}
