import Foundation
import LimitsCore

/// Made-up figures for screenshots ("--demo panel"). Nothing here is read from a service.
enum Demo {
    enum Scene: Equatable {
        /// Only the menu bar item. The script clicks on it.
        case idle
        case panel, problems, settings, menuBar
        case connect(String)
    }

    /// What the app was started to show. Nil in ordinary use.
    static let scene: Scene? = {
        let words = CommandLine.arguments
        if words.contains("--smoke-test") { return .settings }
        guard let place = words.firstIndex(of: "--demo") else { return nil }
        let name = words.dropFirst(place + 1).first ?? "panel", service = words.dropFirst(place + 2).first ?? "chatgpt"
        switch name {
        case "idle": return .idle
        case "problems": return .problems
        case "settings": return .settings
        case "menu-bar": return .menuBar
        case "connect": return .connect(service)
        default: return .panel
        }
    }()

    /// The dark look, whatever the system has: "--demo panel --dark".
    static let isDark = scene != nil && CommandLine.arguments.contains("--dark")

    /// Tells the script that takes the pictures what happened.
    static func log(_ text: String) {
        if scene != nil { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    }

    static func content(now: Date) -> ([Account], [UUID: AccountState]) {
        var accounts: [Account] = [], states: [UUID: AccountState] = [:]
        for sample in scene == .problems ? problems(now) : everyday(now) {
            let account = Account(serviceID: sample.service, connectorID: sample.connector, label: sample.label)
            accounts.append(account)
            states[account.id] = AccountState(snapshot: sample.snapshot, error: sample.error)
        }
        return (accounts, states)
    }

    private struct Sample {
        var service: String, connector: String, label = ""
        var snapshot: Snapshot?
        var error: FetchError?
    }

    private static func window(_ kind: LimitWindow.Kind, _ title: String, left: Double, until reset: Date, isSide: Bool = false) -> LimitWindow {
        LimitWindow(id: title, kind: kind, title: title, usedFraction: 1 - left, resetsAt: reset, isSide: isSide)
    }

    private static func everyday(_ now: Date) -> [Sample] {
        func hours(_ count: Double) -> Date { now.addingTimeInterval(count * 3600) }
        return [
            Sample(service: "chatgpt", connector: "site", snapshot: Snapshot(plan: "Plus", windows: [window(.session, "5 часов", left: 0.78, until: hours(3.2)), window(.weekly, "Неделя", left: 0.57, until: hours(98))], fetchedAt: now)),
            Sample(service: "claude", connector: "claude-code", snapshot: Snapshot(windows: [window(.session, "5 часов", left: 0.41, until: hours(1.4)), window(.weekly, "Неделя", left: 0.08, until: hours(44))], fetchedAt: now)),
            Sample(service: "grok", connector: "grok-cli", snapshot: Snapshot(plan: "Premium", windows: [window(.weekly, "Неделя", left: 0.72, until: hours(120))], fetchedAt: now)),
            Sample(service: "kimi", connector: "kimi-ai", snapshot: Snapshot(windows: [window(.session, "5 часов", left: 0.94, until: hours(4.6)), window(.monthly, "Месяц", left: 0.24, until: hours(260))], fetchedAt: now)),
            Sample(service: "elevenlabs", connector: "key", snapshot: Snapshot(plan: "Creator", windows: [window(.monthly, "Месяц", left: 0.63, until: hours(410))], fetchedAt: now)),
            Sample(service: "deepseek", connector: "key", snapshot: Snapshot(balances: [Balance(id: "USD", title: "Баланс", amount: 18.4, unit: .money("USD"))], fetchedAt: now)),
            Sample(service: "openrouter", connector: "key", snapshot: Snapshot(balances: [Balance(id: "credits", title: "Баланс", amount: 42.15, unit: .money("USD"))], fetchedAt: now)),
        ]
    }

    /// Everything that can go wrong, with the longest texts.
    private static func problems(_ now: Date) -> [Sample] {
        func hours(_ count: Double) -> Date { now.addingTimeInterval(count * 3600) }
        let earlier = hours(-7)
        return [
            Sample(service: "gemini", connector: "antigravity", snapshot: Snapshot(windows: [
                window(.session, "5 часов", left: 0.9, until: hours(2)), window(.weekly, "Неделя", left: 0, until: hours(30)),
                window(.session, "5 часов · Claude and GPT", left: 0.5, until: hours(2), isSide: true),
                window(.weekly, "Неделя · Claude and GPT", left: 0.2, until: hours(30), isSide: true)], fetchedAt: now)),
            Sample(service: "claude", connector: "claude-code", label: "рабочий", snapshot: Snapshot(windows: [
                window(.session, "5 часов", left: 0.3, until: hours(-1)), window(.weekly, "Неделя", left: 0.35, until: hours(44))],
                note: "Обновляется, пока вы работаете в Claude Code.", fetchedAt: earlier)),
            Sample(service: "alibaba-coding-plan", connector: "global", snapshot: Snapshot(plan: "Pro", windows: [window(.monthly, "Месяц", left: 0.6, until: hours(200))], fetchedAt: earlier), error: .robotCheck),
            Sample(service: "deepseek", connector: "key", snapshot: Snapshot(balances: [Balance(id: "USD", title: "Баланс", amount: 0, unit: .money("USD"))], fetchedAt: earlier), error: .notSignedIn),
            Sample(service: "claude-api", connector: "key", snapshot: Snapshot(figures: [Figure(id: "month", title: "Потрачено за месяц", amount: 1234.5, unit: .money("USD"))], fetchedAt: now)),
            Sample(service: "nous", connector: "hermes", error: .forbidden("Вход Hermes устарел. Откройте Hermes, он обновит его сам.")),
        ]
    }
}
