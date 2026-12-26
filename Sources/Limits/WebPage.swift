import AppKit
import LimitsCore
import WebKit

/// A page of a service, opened with the sign-in of one account. Requests run inside
/// the page, exactly like the ones that the service's own site makes.
@MainActor
final class WebPage: NSObject {
    let view: WKWebView
    private var navigation: CheckedContinuation<Void, any Error>?
    private var timeout: Task<Void, Never>?
    private var isCancelled = false

    /// Every account has a cookie store of its own, so two accounts of one service do not mix.
    init(account: UUID) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: account)
        configuration.preferences.isElementFullscreenEnabled = false
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800), configuration: configuration)
        super.init()
        view.navigationDelegate = self
    }

    static func forget(account: UUID) async {
        // WebKit refuses while a page still uses the store, so it is asked again. What
        // is left even then goes at the next launch.
        wakeWebKit()
        for _ in 0..<5 {
            if (try? await WKWebsiteDataStore.remove(forIdentifier: account)) != nil { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Deletes the sign-ins of accounts that are no longer in the list.
    static func forgetAll(except accounts: Set<UUID>) async {
        wakeWebKit()
        let stored = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.fetchAllDataStoreIdentifiers { continuation.resume(returning: $0) }
        }
        for id in stored where !accounts.contains(id) { try? await WKWebsiteDataStore.remove(forIdentifier: id) }
    }

    /// The calls that list and delete stores crash when nothing else has started WebKit before them.
    private static func wakeWebKit() { _ = WKWebsiteDataStore.default() }

    /// Sites may open other sites, but not other apps on this Mac.
    static func mayOpen(_ url: URL?) -> WKNavigationActionPolicy {
        ["https", "about", "blob", "data"].contains(url?.scheme?.lowercased()) ? .allow : .cancel
    }

    func open(_ url: URL) async throws {
        finish(with: .failure(CancellationError()))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            navigation = continuation
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled, let self else { return }
                // Some sites keep loading for ever. The page is ready for requests all the same.
                finish(with: view.url?.host() == url.host() ? .success(()) : .failure(FetchError.offline))
            }
            view.load(URLRequest(url: url, timeoutInterval: 25))
        }
        // A signed-out site sends the page on to its sign-in address, sometimes a moment later.
        var last = view.url, quiet = 0
        while quiet < 4 {
            try await Task.sleep(for: .milliseconds(250))
            quiet = view.url == last ? quiet + 1 : 0
            last = view.url
        }
        guard view.url?.host() == url.host() else { throw FetchError.notSignedIn }
    }

    func stop() {
        finish(with: .failure(CancellationError()))
        view.stopLoading()
        view.navigationDelegate = nil
    }

    /// Ends the requests that are still running in the page, so that its sign-in can be deleted.
    func cancel() {
        isCancelled = true
        stop()
        view.loadHTMLString("", baseURL: nil)
    }

    private func finish(with result: Result<Void, any Error>) {
        timeout?.cancel()
        timeout = nil
        let waiting = navigation
        navigation = nil
        waiting?.resume(with: result)
    }

    private func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        if isCancelled { throw CancellationError() }
        do {
            // The app's own script world: the page's scripts can neither see nor change these calls.
            return try await view.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .defaultClient)
        } catch {
            throw FetchError.offline
        }
    }

    fileprivate func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        let script = """
            const stop = new AbortController();
            const timer = setTimeout(() => stop.abort(), 20000);
            try {
              const options = { method, headers, credentials: 'include', redirect: 'error', signal: stop.signal };
              if (body !== null) options.body = Uint8Array.from(atob(body), c => c.charCodeAt(0));
              const answer = await fetch(url, options);
              const bytes = new Uint8Array(await answer.arrayBuffer());
              let text = '';
              for (let i = 0; i < bytes.length; i += 8192)
                text += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
              const found = {};
              answer.headers.forEach((value, name) => { found[name] = value; });
              return { status: answer.status, headers: found, body: btoa(text) };
            } finally { clearTimeout(timer); }
            """
        let result = try await run(script, [
            "url": request.url.absoluteString,
            "method": request.method,
            // The browser names itself; a page may not set this header.
            "headers": request.headers.filter { $0.key != "User-Agent" },
            "body": request.body.map { $0.base64EncodedString() as Any } ?? NSNull(),
        ])
        guard let fields = result as? [String: Any], let status = fields["status"] as? Int,
              let encoded = fields["body"] as? String, let data = Data(base64Encoded: encoded) else {
            throw FetchError.offline
        }
        return HTTPResponse(status: status, headers: fields["headers"] as? [String: String] ?? [:], body: data)
    }
}

extension WebPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        Self.mayOpen(action.request.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(with: .success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        fail(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(with: .failure(FetchError.offline))
    }

    private func fail(_ error: any Error) {
        // A redirect cancels the first load and starts another one. That is not a failure.
        if (error as NSError).code == NSURLErrorCancelled { return }
        finish(with: .failure(FetchError.offline))
    }
}

extension WebPage: HTTPClient {
    nonisolated func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await perform(request)
    }
}
