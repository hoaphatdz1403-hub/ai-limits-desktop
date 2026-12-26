import Foundation

/// Meta's personal agent at muse.ai. The site has no address for its limits: it calls an action
/// whose name changes with every release, so the name is looked up in the site's own scripts.
enum Muse {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let page = try await context.get(URL(web: "https://muse.ai/"), headers: ["Accept": "text/html"]).checked()
        let html = String(decoding: page.body, as: UTF8.self)
        if html.contains(#""kind":"loggedOut""#) || html.contains(#"\"kind\":\"loggedOut\""#) { throw FetchError.notSignedIn }

        for script in scripts(in: html) {
            guard let url = URL(string: "https://muse.ai/_next/\(script)"),
                  let source = try? await context.get(url, headers: ["Accept": "*/*"]).checked(),
                  let action = action(in: String(decoding: source.body, as: UTF8.self)) else { continue }
            let request = HTTPRequest("POST", URL(web: "https://muse.ai/"),
                                      headers: ["Accept": "text/x-component", "Next-Action": action, "Content-Type": "text/plain;charset=UTF-8"],
                                      body: Data(#"[{"includeAgreement":true}]"#.utf8))
            let answer = try await context.http.send(request).signedIn()
            return try parse(String(decoding: answer.body, as: UTF8.self), now: context.now)
        }
        throw FetchError.badFormat("не нашёл лимиты на сайте Muse")
    }

    static func scripts(in html: String) -> [String] {
        let pattern = /static\/(?:immutable\/)?chunks\/[A-Za-z0-9_\-.\/~()\[\]%]+?\.js/
        var seen = Set<String>()
        let all = html.matches(of: pattern).map { String($0.output) }.filter { seen.insert($0).inserted }
        return Array(all.prefix(200))
    }

    static func action(in source: String) -> String? {
        source.firstMatch(of: /"([0-9a-f]{40,})",[^"]{0,200}"fetchSubscriptionAction"/).map { String($0.output.1) }
    }

    /// The answer is a list of numbered rows. One of them holds the subscription.
    static func parse(_ text: String, now: Date) throws -> Snapshot {
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":"),
                  let row = try? JSON(data: Data(line[line.index(after: colon)...].utf8)), row["success"].bool == true else { continue }
            let subscription = row["subscription"]
            guard let used = subscription["usage"]["percentUsed"].double else { continue }
            var balances: [Balance] = []
            // The bought tokens are counted in millionths of a dollar.
            if let left = subscription["topupBalance"].double, left > 0 {
                balances.append(Balance(id: "topup", title: "Докуплено", amount: left / 1_000_000, unit: .money("USD")))
            }
            return Snapshot(plan: subscription["tier"]["name"].string,
                            windows: [.weekly(used: used / 100, resetsAt: subscription["usage"]["resetsAt"].date)],
                            balances: balances, fetchedAt: now)
        }
        throw FetchError.badFormat("нет лимита Muse")
    }
}
