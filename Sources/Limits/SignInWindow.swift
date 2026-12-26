import AppKit
import LimitsCore
import SwiftUI
import WebKit

/// The window in which the person signs in on the service's own page. The app watches
/// for the moment when the limits can be read and then closes the window.
@MainActor
final class SignInWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    enum Outcome { case connected, cancelled }

    private static var open: [UUID: SignInWindow] = [:]

    private let id: UUID
    private let service: Service
    private let connector: Connector
    private let model: AppModel
    private let window: NSWindow
    private let web: WKWebView
    private let status = SignInStatus()
    private let done: (Outcome) -> Void
    private var popups: [WKWebView: Popup] = [:]
    private var addressWatch: NSKeyValueObservation?
    private var check: Task<Void, Never>?

    private struct Popup {
        let window: NSWindow
        let addressWatch: NSKeyValueObservation
    }

    static func show(service: Service, connector: Connector, account: UUID, model: AppModel, done: @escaping (Outcome) -> Void) {
        if let existing = open[account] { return existing.window.makeKeyAndOrderFront(nil) }
        let controller = SignInWindow(service: service, connector: connector, account: account, model: model, done: done)
        open[account] = controller
        controller.start()
    }

    private init(service: Service, connector: Connector, account: UUID, model: AppModel, done: @escaping (Outcome) -> Void) {
        id = account
        self.service = service
        self.connector = connector
        self.model = model
        self.done = done
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: account)
        web = WKWebView(frame: .zero, configuration: configuration)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 760),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true

        window.title = "Вход: \(service.name)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let bar = NSHostingView(rootView: SignInBar(status: status, service: service) { [weak self] in self?.look(byHand: true) })
        let stack = NSStackView(views: [bar, web])
        stack.orientation = .vertical
        stack.spacing = 0
        bar.setContentHuggingPriority(.required, for: .vertical)
        web.setContentHuggingPriority(.defaultLow, for: .vertical)
        // A stack view does not stretch its views, and a web page has no width of its own.
        for view in [bar, web] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        window.contentView = stack
    }

    private func start() {
        guard case .web(let signIn, _) = connector.kind else { return }
        // The address stays in view, so the person sees whose page asks for the password.
        addressWatch = web.observe(\.url, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.addressChanged() }
        }
        web.load(URLRequest(url: signIn))
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func addressChanged() {
        window.subtitle = web.url?.host() ?? ""
        look(byHand: false)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        WebPage.mayOpen(action.request.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === web { look(byHand: false) }
    }

    /// Reads the limits in a second, hidden page, so the visible one is left alone.
    private func look(byHand: Bool) {
        guard case .web(_, let origin) = connector.kind else { return }
        // A check that the person asked for runs to its end, so its answer always reaches them.
        if !byHand && (web.url?.host() != origin.host() || status.phase == .checking) { return }
        check?.cancel()
        check = Task { [weak self] in
            try? await Task.sleep(for: .seconds(byHand ? 0 : 1.5))
            guard let self, !Task.isCancelled else { return }
            status.phase = byHand ? .checking : status.phase
            do {
                try await model.connect(service: service, connector: connector, secret: nil, id: id)
                finish(.connected)
            } catch is CancellationError {
                return
            } catch let error as FetchError where error == .notSignedIn {
                if byHand { status.phase = .problem("Вход ещё не выполнен. Войдите на странице ниже.") }
            } catch let error as FetchError {
                status.phase = .problem(error.message)
            } catch {
                status.phase = .problem("Не получилось проверить вход")
            }
        }
    }

    private func finish(_ outcome: Outcome) {
        guard Self.open.removeValue(forKey: id) != nil else { return }
        check?.cancel()
        addressWatch = nil
        popups.values.forEach { $0.window.close() }
        popups = [:]
        web.stopLoading()
        window.delegate = nil
        window.close()
        if outcome == .cancelled && !model.accounts.contains(where: { $0.id == id }) {
            let id = id
            Task { await WebPage.forget(account: id) }
        }
        done(outcome)
    }

    func windowWillClose(_ notification: Notification) { finish(.cancelled) }

    // MARK: Sign-in pages that open in a window of their own

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 640), configuration: configuration)
        popup.uiDelegate = self
        popup.navigationDelegate = self
        let popupWindow = NSWindow(contentRect: popup.frame, styleMask: [.titled, .closable, .resizable],
                                   backing: .buffered, defer: false)
        popupWindow.isReleasedWhenClosed = false
        popupWindow.title = "Вход"
        popupWindow.contentView = popup
        popupWindow.center()
        popupWindow.makeKeyAndOrderFront(nil)
        // A page can move its window to another site, so the address follows it.
        let watch = popup.observe(\.url, options: [.initial, .new]) { [weak popupWindow] popup, _ in
            MainActor.assumeIsolated { popupWindow?.title = popup.url?.host() ?? "Вход" }
        }
        popups[popup] = Popup(window: popupWindow, addressWatch: watch)
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        popups.removeValue(forKey: webView)?.window.close()
        look(byHand: false)
    }
}

@MainActor
@Observable
final class SignInStatus {
    enum Phase: Equatable { case waiting, checking, problem(String) }
    var phase = Phase.waiting
}

private struct SignInBar: View {
    let status: SignInStatus
    let service: Service
    let check: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Badge(service: service, size: 24)
            Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if status.phase == .checking { ProgressView().controlSize(.small) }
            Button("Я вошёл", action: check).disabled(status.phase == .checking)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var text: String {
        switch status.phase {
        case .waiting: return "Войдите в \(service.name). Окно закроется само, когда лимиты станут видны."
        case .checking: return "Проверяю лимиты…"
        case .problem(let message): return message
        }
    }
}
