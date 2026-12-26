import Foundation
import LimitsCore
import UserNotifications

/// Tells the person once when a limit falls under a tenth, and again when it is spent.
@MainActor
final class LowLimitAlerts {
    func check(account: Account, old: Snapshot?, new: Snapshot, enabled: Bool) {
        guard enabled, let old, let service = Catalog.service(account.serviceID) else { return }
        for window in new.windows {
            guard let before = old.windows.first(where: { $0.id == window.id }),
                  window.level <= .low, window.level < before.level else { continue }
            let name = account.label.isEmpty ? service.name : "\(service.name) (\(account.label))"
            let content = UNMutableNotificationContent()
            content.title = window.level == .empty ? "\(name): лимит закончился" : "\(name): осталось \(Format.percent(window.remainingFraction))"
            content.body = [window.title, Format.reset(window.resetsAt, now: Date())].compactMap { $0 }.joined(separator: ", ")
            send(content, id: "\(account.id).\(window.id)")
        }
    }

    private func send(_ content: UNMutableNotificationContent, id: String) {
        // The notification center crashes a program that runs outside an .app bundle.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }
}
