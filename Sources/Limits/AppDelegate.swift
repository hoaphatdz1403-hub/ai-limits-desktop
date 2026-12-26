import AppKit
import LimitsCore
import Observation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model: AppModel
    private var item: NSStatusItem?
    fileprivate var panel: PanelController?
    fileprivate var sessionBegan = Date.distantPast
    private var settingsWindow: NSWindow?

    override init() {
        model = AppModel(settings: AppSettings(demo: Demo.scene != nil), demo: Demo.scene != nil)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.menu()
        if Demo.isDark { NSApp.appearance = NSAppearance(named: .darkAqua) }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if !model.isDemo { item.autosaveName = "AILimits" }
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 0, weight: .regular)
        self.item = item
        listenForClicks(on: item)

        let space = PanelSpace()
        let panel = PanelController(space: space, content: AnyView(DashboardView(
            model: model,
            space: space,
            // The picture shows one card open: the second one, which has a note.
            opened: Demo.scene == .problems ? Set(model.accounts.dropFirst().prefix(1).map(\.id)) : [],
            openSettings: { [weak self] in self?.openSettings() },
            contentChanged: { [weak self] in self?.panel?.fitContent() }
        )))
        panel.didClose = { [weak self] in self?.panelClosed() }
        self.panel = panel

        watchHeadline()
        model.start()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)

        if CommandLine.arguments.contains("--smoke-test"), model.isDemo {
            Task { @MainActor in
                self.openSettings()
                guard self.settingsWindow?.isVisible == true, self.item?.button?.image != nil,
                      self.model.headline != nil, !self.model.accounts.isEmpty else { exit(1) }
                print("AI Limits macOS smoke check passed")
                NSApp.terminate(nil)
            }
        } else if let scene = Demo.scene {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.show(scene)
            }
        } else if model.accounts.isEmpty {
            openSettings()
        }
    }

    private func show(_ scene: Demo.Scene) {
        switch scene {
        case .idle: break
        case .panel, .problems: showPanel()
        case .settings: openSettings()
        case .menuBar: showSettings(.menuBar)
        case .connect(let id):
            guard let service = Catalog.service(id), let connector = service.connectors.first else { return }
            model.reconnecting = Account(serviceID: id, connectorID: connector.id)
            openSettings()
        }
    }

    /// A second launch from Finder has no window to show, so it opens the settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    @objc private func woke() {
        // The network needs a moment after the Mac wakes up.
        Task {
            try? await Task.sleep(for: .seconds(5))
            await model.refresh()
        }
    }

    // MARK: Menu bar item

    /// Redraws the item every time something that it shows changes.
    private func watchHeadline() {
        withObservationTracking {
            draw(model.headline, showsPercent: model.settings.showsPercent)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchHeadline() }
        }
    }

    private func draw(_ headline: AppModel.Headline?, showsPercent: Bool) {
        guard let button = item?.button else { return }
        var left: Double?, level: Level?, amount: String?, title: String?
        switch headline?.value {
        case .limit(let window):
            (left, level) = (window.remainingFraction, window.level)
            (amount, title) = (Format.percent(window.remainingFraction), window.title)
        case .balance(let balance):
            // A balance has no full size to compare with, so the ring only tells money from no money.
            (left, level) = balance.amount > 0 ? (1, .high) : (0, .empty)
            (amount, title) = (Format.amount(balance.amount, balance.unit), balance.title)
        case nil: break
        }
        button.image = StatusIcon.image(remaining: left, level: level)
        button.title = showsPercent ? amount.map { " " + $0 } ?? "" : ""
        let text = headline.map { "\($0.service.name), \(title ?? ""): осталось \(amount ?? "")" }
        button.toolTip = text ?? "Лимиты нейросетей"
        button.setAccessibilityLabel(text ?? "Лимиты нейросетей")
    }

    private func listenForClicks(on item: NSStatusItem) {
        #if compiler(>=6.4)
        // Since macOS 27 the system draws the menu bar and tells the app when to open.
        if #available(macOS 27.0, *) { item.expandedInterfaceDelegate = self }
        #endif
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
    }

    private func panelClosed() {
        Demo.log("panel closed")
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) { item?.expandedInterfaceSession?.cancel() }
        #endif
    }

    @objc private func clicked() {
        Demo.log("action, event \(NSApp.currentEvent.map { String($0.type.rawValue) } ?? "none")")
        // Since macOS 27 a mouse click begins a session, and only a press by VoiceOver or a script comes here.
        // Should both come for one click, the first one counts.
        if Date().timeIntervalSince(sessionBegan) < 0.25 { return }
        if NSApp.currentEvent?.type == .rightMouseUp { return showMenu() }
        if panel?.isVisible == true || panel?.hasJustClosed == true { panel?.close() } else { showPanel() }
    }

    fileprivate func showPanel() {
        guard let button = item?.button else { return }
        model.panelOpened()
        panel?.open(below: button)
        Demo.log("panel open: \(panel?.summary ?? ""), item \(button.window.map { "\($0.frame)" } ?? "none")")
    }

    private func showMenu() {
        panel?.close()
        let menu = NSMenu()
        menu.addItem(withTitle: "Обновить", action: #selector(refreshNow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Настройки…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Завершить «Лимиты»", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item?.menu = menu
        item?.button?.performClick(nil)
        item?.menu = nil
    }

    @objc private func refreshNow() { Task { await model.refresh(byHand: true) } }

    // MARK: Settings

    @objc func openSettings() { showSettings(.services) }

    private func showSettings(_ pane: SettingsView.Pane) {
        panel?.close()
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model, pane: pane)))
            window.title = "Лимиты"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Without a main menu, ⌘V does not work in the key field and on sign-in pages.
    private static func menu() -> NSMenu {
        let bar = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "Завершить «Лимиты»", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app

        let edit = NSMenu(title: "Правка")
        edit.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Выбрать всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        bar.addItem(withTitle: "Правка", action: nil, keyEquivalent: "").submenu = edit

        let window = NSMenu(title: "Окно")
        window.addItem(withTitle: "Закрыть", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        bar.addItem(withTitle: "Окно", action: nil, keyEquivalent: "").submenu = window
        return bar
    }
}

#if compiler(>=6.4)
@available(macOS 27.0, *)
extension AppDelegate: @MainActor NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        Demo.log("session began")
        sessionBegan = Date()
        if panel?.hasJustClosed == true {
            Demo.log("this click has just closed the panel")
            return session.cancel()
        }
        showPanel()
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        Demo.log("session ended")
        panel?.close()
    }
}
#endif
