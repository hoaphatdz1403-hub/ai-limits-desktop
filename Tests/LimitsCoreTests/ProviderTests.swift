import Foundation
import Testing
@testable import LimitsCore

private let now = Date(timeIntervalSince1970: 1_798_140_000)

/// Answers from a list and remembers what was asked.
private final class FakeHTTP: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(match: String, response: HTTPResponse)]
    private(set) var requests: [HTTPRequest] = []

    init(_ answers: [(String, Int, String)]) {
        self.answers = answers.map { ($0.0, HTTPResponse(status: $0.1, headers: ["Content-Type": "application/json"], body: Data($0.2.utf8))) }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock {
            requests.append(request)
            return answers.first { request.url.absoluteString.contains($0.match) }?.response ?? HTTPResponse(status: 404, body: Data())
        }
    }
}

private func json(_ text: String) throws -> JSON { try JSON(data: Data(text.utf8)) }
private func context(_ http: FakeHTTP, _ secret: String? = "secret") -> FetchContext { FetchContext(http: http, secret: secret, now: now) }

private func isClose(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.0001 } ?? false }

@Suite struct KeyProviderTests {
    @Test func deepSeekKeepsCurrenciesApart() async throws {
        let http = FakeHTTP([("/user/balance", 200, #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"},{"currency":"USD","total_balance":"5.25"}]}"#)])
        let snapshot = try await DeepSeek.fetch(context(http))
        #expect(snapshot.balances.map(\.amount) == [110, 5.25])
        #expect(http.requests[0].headers["Authorization"] == "Bearer secret")
        #expect(http.requests[0].url.host == "api.deepseek.com")
    }

    @Test func aBadKeyAsksToSignIn() async throws {
        let http = FakeHTTP([("/user/balance", 401, "{}")])
        await #expect(throws: FetchError.notSignedIn) { try await DeepSeek.fetch(context(http)) }
        await #expect(throws: FetchError.notSignedIn) { try await DeepSeek.fetch(context(http, "  ")) }
    }

    @Test func openRouterShowsBalanceAndKeyLimit() async throws {
        let http = FakeHTTP([
            ("/v1/key", 200, #"{"data":{"label":"k","limit":100,"limit_remaining":74.5,"limit_reset":"monthly","usage":25.5,"usage_daily":1,"usage_weekly":2,"usage_monthly":25.5}}"#),
            ("/v1/credits", 200, #"{"data":{"total_credits":100.5,"total_usage":25.75}}"#),
        ])
        let snapshot = try await OpenRouter.fetch(context(http))
        #expect(isClose(snapshot.balances.first?.amount, 74.75))
        #expect(isClose(snapshot.windows.first?.remainingFraction, 0.745))
        // 1 January 2027, 00:00 UTC
        #expect(snapshot.windows.first?.resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
        #expect(snapshot.note == nil)
    }

    @Test func openRouterWorksWithAnOrdinaryKey() async throws {
        let http = FakeHTTP([
            ("/v1/key", 200, #"{"data":{"label":"k","limit":null,"limit_remaining":null,"usage_daily":1,"usage_weekly":2,"usage_monthly":3}}"#),
            ("/v1/credits", 403, #"{"error":{"code":403}}"#),
        ])
        let snapshot = try await OpenRouter.fetch(context(http))
        #expect(snapshot.balances.isEmpty && snapshot.windows.isEmpty && snapshot.note != nil)
        #expect(snapshot.figures.map(\.amount) == [3, 2, 1])
    }

    @Test func aFailedBalanceIsNotAWrongKey() async throws {
        let http = FakeHTTP([("/v1/key", 200, #"{"data":{"label":"k"}}"#), ("/v1/credits", 503, "{}")])
        await #expect(throws: FetchError.http(503)) { try await OpenRouter.fetch(context(http)) }
    }

    @Test func unreadableAmountsAreNotZero() async throws {
        #expect(throws: FetchError.self) { try DeepSeek.parse(try json(#"{"balance_infos":[{"currency":"USD","total":"5.25"}]}"#), now: now) }
        #expect(try DeepSeek.parse(try json(#"{"balance_infos":[]}"#), now: now).balances[0].amount == 0)
        #expect(throws: FetchError.self) { try ClaudeAPI.parse(try json(#"{"error":"x"}"#), now: now) }
        #expect(throws: FetchError.self) { try ClaudeAPI.parse(try json(#"{"data":[{"cost":{}}]}"#), now: now) }
    }

    @Test func weeklyResetIsMondayInUTC() {
        // The day in question is a Thursday, so the next Monday is 28 December.
        #expect(UTC.nextWeek(after: now) == Date(timeIntervalSince1970: 1_798_416_000))
        #expect(UTC.nextDay(after: now) == Date(timeIntervalSince1970: 1_798_156_800))
    }

    @Test func elevenLabs() async throws {
        let http = FakeHTTP([("/v1/user/subscription", 200, #"{"tier":"creator","character_count":25000,"character_limit":100000,"next_character_count_reset_unix":1799000000,"character_refresh_period":"monthly_period"}"#)])
        let snapshot = try await ElevenLabs.fetch(context(http))
        #expect(isClose(snapshot.windows[0].remainingFraction, 0.75) && snapshot.plan == "Creator")
        #expect(http.requests[0].headers["xi-api-key"] == "secret" && http.requests[0].headers["Authorization"] == nil)

        let limited = FakeHTTP([("/v1/user/subscription", 401, #"{"detail":{"status":"missing_permissions"}}"#)])
        do {
            _ = try await ElevenLabs.fetch(context(limited))
            Issue.record("a key without the permission must fail")
        } catch FetchError.forbidden {}
    }

    @Test func kimiTakesTheFullerOfTwoAnswers() throws {
        let snapshot = try Kimi.parse(try json(#"{"usages":{"limit_5h":{"used_ratio":0,"reset_time":"2026-12-24T22:00:00Z"},"limit_month_total":{"used_ratio":"0.4","reset_time":"2027-01-01T00:00:00Z"}},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"100","resetTime":"2026-12-24T22:00:00.449979Z"}}],"boosterWallet":{"balance":{"type":"BOOSTER","amount":"20000000000","amountLeft":"10000000000"},"monthlyChargeLimit":{"currency":"CNY","priceInCents":"20000"}}}"#), now: now)
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows[0].title == "5 часов" && snapshot.windows[0].remainingFraction == 0)
        #expect(isClose(snapshot.windows[1].remainingFraction, 0.6))
        #expect(snapshot.balances == [Balance(id: "extra", title: "Дополнительно", amount: 100, unit: .money("CNY"))])
    }

    @Test func openCodeGo() async throws {
        let http = FakeHTTP([("/inference/go/v1/usage", 200, #"{"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"2026-12-25T00:20:00.000Z"},"weekly":{"status":"rate-limited","percent":100,"resetsAt":"2026-12-28T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2027-01-01T00:00:00.000Z"}}}"#)])
        let snapshot = try await OpenCodeGo.fetch(context(http))
        #expect(snapshot.windows.map(\.remainingFraction) == [1, 0, 0.5])
        #expect(snapshot.windows[0].resetsAt == nil)
        #expect(snapshot.tightest?.kind == .weekly && snapshot.tightest?.level == .empty)
    }

    @Test func moonshotShowsDebt() throws {
        let snapshot = try Moonshot.parse(try json(#"{"code":0,"data":{"available_balance":5,"voucher_balance":5,"cash_balance":-2.5}}"#), currency: "USD", now: now)
        #expect(snapshot.balances.map(\.amount) == [5, 5, -2.5])
    }

    @Test func xaiTurnsTheLedgerAround() async throws {
        let http = FakeHTTP([
            ("/validation", 200, #"{"scope":"SCOPE_TEAM","scopeId":"team-1"}"#),
            ("/teams/team-1/prepaid/balance", 200, #"{"changes":[],"total":{"val":"-1000"}}"#),
            ("/invoice/preview", 200, #"{"coreInvoice":{"amountAfterVat":"0","prepaidCreditsUsed":{"val":"-7"}}}"#),
        ])
        #expect(isClose(try await XAI.fetch(context(http)).balances[0].amount, 9.93))
    }

    @Test func openAICostsReadEveryPage() async throws {
        let http = FakeHTTP([
            ("page=next", 200, #"{"data":[{"results":[{"amount":{"value":"1.5","currency":"usd"}}]}],"has_more":false}"#),
            ("/organization/costs", 200, #"{"data":[{"results":[{"amount":{"value":0.06,"currency":"usd"}}]}],"has_more":true,"next_page":"next"}"#),
        ])
        let snapshot = try await OpenAIAPI.fetch(context(http))
        #expect(isClose(snapshot.figures[0].amount, 1.56) && http.requests.count == 2)
        // The month starts on 1 December 2026, 00:00 UTC.
        #expect(http.requests[0].url.absoluteString.contains("start_time=1796083200"))
    }

    @Test func claudeCostsAreCents() throws {
        let snapshot = try ClaudeAPI.parse(try json(#"{"data":[{"cost":{"currency":"USD","amount":"41280.000000"}}]}"#), now: now)
        #expect(isClose(snapshot.figures[0].amount, 412.8))
    }
}

@Suite struct ChatGPTTests {
    private let usage = #"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":22,"limit_window_seconds":18000,"reset_at":1798150000},"secondary_window":{"used_percent":43,"limit_window_seconds":604800,"reset_after_seconds":3600}},"credits":{"has_credits":true,"unlimited":false,"balance":"12.5"},"additional_rate_limits":[{"limit_name":"Spark","rate_limit":{"primary_window":{"used_percent":30,"limit_window_seconds":18000,"reset_at":1798150000},"secondary_window":null}}]}"#

    @Test func readsTheSite() async throws {
        let http = FakeHTTP([("/api/auth/session", 200, #"{"accessToken":"token","account":{"id":"acc"}}"#), ("/wham/usage", 200, usage)])
        let snapshot = try await ChatGPT.fetchFromSite(context(http, nil))
        #expect(snapshot.plan == "Plus")
        #expect(snapshot.windows.map(\.title) == ["5 часов", "Неделя", "5 часов · Spark"])
        #expect(snapshot.windows[1].resetsAt == now.addingTimeInterval(3600))
        #expect(snapshot.balances.first?.amount == 12.5)
        #expect(http.requests[1].headers["Authorization"] == "Bearer token" && http.requests[1].headers["ChatGPT-Account-Id"] == "acc")
    }

    @Test func noTokenMeansNoSignIn() async throws {
        let http = FakeHTTP([("/api/auth/session", 200, "{}")])
        await #expect(throws: FetchError.notSignedIn) { try await ChatGPT.fetchFromSite(context(http, nil)) }
    }

    @Test func readsCodexAmongNotifications() async throws {
        let output = """
        {"id":1,"result":{"userAgent":"x"}}
        {"method":"account/updated","params":{}}
        {"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":60,"windowDurationMins":10080,"resetsAt":1798150000},"secondary":null,"planType":"pro"},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":60}}}}}
        """
        let snapshot = try await ChatGPT.fetchFromCodex(context(FakeHTTP([]), output))
        // On a plan without the 5-hour limit the week comes first.
        #expect(snapshot.windows.count == 1 && snapshot.windows[0].kind == .weekly && isClose(snapshot.windows[0].remainingFraction, 0.4))
        await #expect(throws: FetchError.notSignedIn) {
            try await ChatGPT.fetchFromCodex(context(FakeHTTP([]), #"{"id":2,"error":{"code":-32600,"message":"not logged in"}}"#))
        }
        do {
            _ = try await ChatGPT.fetchFromCodex(context(FakeHTTP([]), #"{"id":2,"error":{"code":-32603,"message":"failed to fetch codex rate limits: timeout"}}"#))
            Issue.record("a failed request must not look like limits")
        } catch FetchError.nothingToShow {}
    }
}

@Suite struct CommandProviderTests {
    @Test func grok() throws {
        let snapshot = try Grok.parse(try json(#"{"status":"ok","plan":"Premium","period":"weekly","usedPercent":27.5,"resetsAt":"2026-12-27T20:40:39Z","payAsYouGo":{"mode":"limited","usedCents":1250,"limitCents":5000},"partialFailure":null}"#), now: now)
        #expect(snapshot.windows[0].kind == .weekly && isClose(snapshot.windows[0].remainingFraction, 0.725))
        #expect(snapshot.windows[1].limit == 50 && isClose(snapshot.windows[1].remainingFraction, 0.75))
    }

    @Test func museCode() throws {
        let snapshot = try MuseCode.parse(try json(#"{"schemaVersion":1,"allowance":{"tier":"Muse Code Max Usage","window":{"usedPercent":17.25,"resetsAtMs":1798150000000},"weekly":{"usedPercent":90,"resetsAtMs":1798250000000},"asOfMs":1798130000000},"reason":null}"#), now: now)
        #expect(snapshot.windows.map(\.title) == ["5 часов", "Неделя"] && isClose(snapshot.windows[1].remainingFraction, 0.1))
        #expect(snapshot.fetchedAt == Date(timeIntervalSince1970: 1_798_130_000))
        #expect(throws: FetchError.notSignedIn) { try MuseCode.parse(try json(#"{"allowance":null,"reason":"not_logged_in"}"#), now: now) }
    }

    @Test func antigravitySkipsUnknownLimits() throws {
        let snapshot = try Antigravity.parse(try json(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.86,"reset_time":"2026-12-27T18:40:27Z"},{"id":"gemini-5h","window":"5h","disabled":true,"remaining_fraction":1}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":0.5,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}"#), now: now)
        #expect(snapshot.windows.map(\.title) == ["Неделя", "5 часов · Claude and GPT"])
        #expect(snapshot.windows[1].resetsAt == nil && isClose(snapshot.windows[0].remainingFraction, 0.86))
    }

    @Test func versionCheck() {
        let check = Command.Check.version(atLeast: [1, 5, 22])
        #expect(check.passes("agy version 1.5.22 (abc)") && check.passes("1.6.0") && check.passes("2.0"))
        #expect(!check.passes("1.5.3") && !check.passes("unknown"))
        #expect(Command.Check.help(contains: "usage").passes("Commands:\n  login\n  usage   Show usage"))
        #expect(!Command.Check.help(contains: "usage").passes("Usage: muse [prompt]"))
    }

    @Test func qwenAndAlibaba() throws {
        let qwen = try QwenTokenPlan.parse(try json(#"{"individual":{"status":"active","specCode":"lite","monthlyCredits":{"usedPct":25,"remainingPct":75,"resetTime":"2027-01-10T00:00:00.000Z"}}}"#), now: now)
        #expect(qwen.windows.count == 1 && qwen.windows[0].remainingFraction == 0.75 && qwen.plan == "Lite")
        let token = try AlibabaPlan.parseTokenPlan(try json(#"{"per1MonthPercentage":0.5,"per1MonthResetTime":1799000000000,"hasQuotaData":true}"#), now: now)
        #expect(token.windows.map(\.kind) == [.monthly] && token.windows[0].remainingFraction == 0.5)
        let coding = try AlibabaPlan.parseCodingPlan(try json(#"{"instanceType":"pro","per5Hour":{"usedQuota":120,"totalQuota":6000,"resetTime":1798150000000},"perWeek":{"usedQuota":900,"totalQuota":45000},"perBillMonth":{"usedQuota":45000,"totalQuota":90000}}"#), now: now)
        #expect(coding.windows.map(\.kind) == [.session, .weekly, .monthly] && coding.windows[2].remainingFraction == 0.5)
    }
}

@Suite struct ConsoleTests {
    private let user = #"{"data":{"secToken":"tok+en"}}"#

    @Test func readsTokenPlanFromNestedText() async throws {
        let http = FakeHTTP([("/tool/user/info.json", 200, user),
                             ("cs-data.qwencloud.com", 200, #"{"code":"200","data":{"success":true,"DataV2":{"ret":["SUCCESS::"],"data":{"data":"{\"per1MonthPercentage\":0.5,\"per1MonthResetTime\":1799000000000}"}}}}"#)])
        let snapshot = try await AlibabaConsole.qwen.fetchTokenPlan(context(http, nil))
        #expect(snapshot.windows.count == 1 && snapshot.windows[0].remainingFraction == 0.5)
        let body = String(decoding: http.requests[1].body ?? Data(), as: UTF8.self)
        #expect(body.contains("sec_token=tok%2Ben") && body.contains("QWENCLOUD"))
    }

    @Test func noticesAMissingSignIn() async throws {
        let http = FakeHTTP([("/tool/user/info.json", 200, user), ("data/api.json", 200, #"{"code":"ConsoleNeedLogin","message":"x"}"#)])
        await #expect(throws: FetchError.notSignedIn) { try await AlibabaConsole.china.fetchTokenPlan(context(http, nil)) }
    }

    @Test func namesOtherErrorsOfTheConsole() async throws {
        for (answer, isError) in [(#"{"code":"PostonlyOrTokenError","message":"token error"}"#, true), (#"{"code":"200","data":{"success":true}}"#, false)] {
            let http = FakeHTTP([("/tool/user/info.json", 200, user), ("data/api.json", 200, answer)])
            do {
                _ = try await AlibabaConsole.international.fetchTokenPlan(context(http, nil))
                Issue.record("there are no figures to show")
            } catch FetchError.nothingToShow(let why) {
                #expect(why.contains("PostonlyOrTokenError") == isError)
            }
        }
    }

    @Test func readsCodingPlan() async throws {
        let http = FakeHTTP([("/tool/user/info.json", 200, user),
                             ("data/api.json", 200, #"{"data":{"codingPlanInstanceInfos":[{"codingPlanQuotaInfo":{"per5HourUsedQuota":60,"per5HourTotalQuota":6000,"per5HourQuotaNextRefreshTime":1798150000000,"perWeekUsedQuota":9000,"perWeekTotalQuota":45000,"perBillMonthUsedQuota":9000,"perBillMonthTotalQuota":90000}}]}}"#)])
        let snapshot = try await AlibabaConsole.international.fetchCodingPlan(context(http, nil))
        #expect(snapshot.windows.count == 3 && isClose(snapshot.windows[1].remainingFraction, 0.8))
    }
}

@Suite struct MuseTests {
    private let action = String(repeating: "ab12", count: 11)

    @Test func findsTheActionInTheScripts() async throws {
        let http = FakeHTTP([
            ("chunks/one.js", 200, "nothing here"),
            ("chunks/app/two-3f.js", 200, #"x=(0,r.createServerReference)("\#(action)",r.callServer,void 0,r.findSourceMapURL,"fetchSubscriptionAction")"#),
            ("https://muse.ai/", 200, #"<script src="/_next/static/chunks/one.js"></script><script src="/_next/static/chunks/app/two-3f.js"></script>1:{"success":true}"#),
        ])
        // The page and the action share one address, so the fake answers both with the page.
        await #expect(throws: FetchError.self) { try await Muse.fetch(context(http, nil)) }
        #expect(http.requests.last?.headers["Next-Action"] == action && http.requests.last?.method == "POST")
    }

    @Test func readsTheAnswer() throws {
        let snapshot = try Muse.parse("0:{\"a\":\"$@1\"}\n1:{\"success\":true,\"subscription\":{\"tier\":{\"name\":\"Maximum\"},\"usage\":{\"percentUsed\":3,\"resetsAt\":1798150000},\"topupBalance\":60000000}}\n", now: now)
        #expect(snapshot.plan == "Maximum" && isClose(snapshot.windows[0].remainingFraction, 0.97) && snapshot.balances[0].amount == 60)
    }
}

@Suite struct NousTests {
    @Test func skipsAnExpiredToken() throws {
        let file = try json(#"[{"providers":{"nous":{"access_token":"old","expires_at":"2026-12-24T10:00:00.123456+00:00"}},"credential_pool":{"nous":[{"access_token":"new","expires_at":"2026-12-24T20:00:00+00:00"}]}}]"#)
        #expect(try Nous.token(in: file, now: now) == "new")
        let profiles = try json(#"[{"access_token":"main","expires_at":"2026-12-24T19:00:00Z"},{"access_token":"profile","expires_at":"2026-12-24T21:00:00Z"}]"#)
        #expect(try Nous.token(in: profiles, now: now) == "profile")
        let expired = try json(#"[{"access_token":"old","expires_at":"2026-12-24T10:00:00+00:00"}]"#)
        #expect(throws: FetchError.self) { try Nous.token(in: expired, now: now) }
        #expect(throws: FetchError.notSignedIn) { try Nous.token(in: try json("[{}]"), now: now) }
    }

    @Test func readsBothKindsOfPlan() throws {
        let gauges = try Nous.parse(try json(#"{"subscription":{"plan":"Ultra","monthly_credits":0,"credits_remaining":0},"purchased_credits_remaining":2.5,"usage_window":{"gauges":[{"id":"day","used_bp":8,"resets_at_ms":1798150000000},{"id":"week","used_bp":3915,"resets_at_ms":1798250000000},{"id":"month","used_bp":4041,"resets_at_ms":1798761459000},{"id":"broken","used_bp":20000}]}}"#), now: now)
        #expect(gauges.windows.map(\.title) == ["День", "Неделя", "Месяц"] && isClose(gauges.windows[1].remainingFraction, 0.6085))
        #expect(gauges.balances.map(\.amount) == [2.5])
        let credits = try Nous.parse(try json(#"{"subscription":{"plan":"Ultra","monthly_credits":"220","credits_remaining":"55","current_period_end":"2027-01-12T04:29:00.000Z"},"purchased_credits_remaining":0}"#), now: now)
        #expect(credits.windows.count == 1 && isClose(credits.windows[0].remainingFraction, 0.25) && credits.balances.isEmpty)
    }
}

@Suite struct ClaudeTests {
    @Test func readsTheStatusLine() throws {
        let snapshot = try Claude.parse(try json(#"{"saved_at":1798139000,"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1798150000},"seven_day":{"used_percentage":92,"resets_at":1798250000}}}"#))
        #expect(isClose(snapshot.windows[1].remainingFraction, 0.08) && snapshot.windows[1].level == .low)
        #expect(snapshot.fetchedAt == Date(timeIntervalSince1970: 1_798_139_000))
    }

    @Test func settingsComeBackAsTheyWere() throws {
        let original = Data(#"{"model":"opus","statusLine":{"type":"command","command":"~/bin/line.sh","padding":2}}"#.utf8)
        let installed = try Claude.install(script: "/tmp/a b/it's.sh", into: original)
        #expect(installed.previous == "~/bin/line.sh")
        let changed = try json(String(decoding: installed.settings, as: UTF8.self))
        #expect(changed["statusLine"]["command"].string == #"'/tmp/a b/it'\''s.sh'"# && changed["model"].string == "opus")
        #expect(changed["statusLine"]["padding"].double == 2)

        // Installing twice must not make the script its own predecessor.
        #expect(try Claude.install(script: "/tmp/a b/it's.sh", into: installed.settings).previous == nil)

        let restored = try #require(try Claude.uninstall(script: "/tmp/a b/it's.sh", previous: installed.previous, from: installed.settings))
        #expect(try JSON(data: restored) == JSON(data: original))
    }

    @Test func leavesForeignSettingsAlone() throws {
        #expect(throws: FetchError.self) { try Claude.install(script: "/s", into: Data("{ broken".utf8)) }
        let foreign = Data(#"{"statusLine":{"type":"command","command":"other"}}"#.utf8)
        #expect(try Claude.uninstall(script: "/s", previous: nil, from: foreign) == nil)
        let empty = try Claude.install(script: "/s", into: nil)
        #expect(empty.previous == nil)
        let cleared = try #require(try Claude.uninstall(script: "/s", previous: nil, from: empty.settings))
        #expect(try JSON(data: cleared) == .object([:]))
    }
}

#if os(macOS)
@Suite struct StatusLineScriptTests {
    /// Runs the real script with the system's own tools, the way Claude Code does.
    @Test func keepsTheLimitsAndRunsThePreviousLine() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("it's a test \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("limits.json"), previous = folder.appendingPathComponent("previous")
        let script = folder.appendingPathComponent("line.sh")
        try "/bin/cat | /usr/bin/wc -c | /usr/bin/tr -d ' '".write(to: previous, atomically: true, encoding: .utf8)
        try Claude.script(output: output.path, previousCommandFile: previous.path).write(to: script, atomically: true, encoding: .utf8)

        func run(_ input: String) throws -> String {
            let process = Process(), feed = Pipe(), answer = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path]
            process.standardInput = feed
            process.standardOutput = answer
            try process.run()
            feed.fileHandleForWriting.write(Data(input.utf8))
            try feed.fileHandleForWriting.close()
            let text = String(decoding: answer.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let input = #"{"model":{"id":"x"},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1798150000}}}"#
        #expect(try run(input) == String(input.utf8.count))
        let snapshot = try Claude.parse(try JSON(data: Data(contentsOf: output)))
        #expect(isClose(snapshot.windows.first?.remainingFraction, 0.765))

        // Before the first answer of a session there are no limits. The old ones must stay.
        #expect(try run(#"{"model":{"id":"x"}}"#) == "20")
        #expect(try Claude.parse(try JSON(data: Data(contentsOf: output))).windows.count == 1)
    }
}
#endif

@Suite struct RobustnessTests {
    @Test func costPaginationMustAdvance() async throws {
        for body in [
            #"{"data":[],"has_more":true}"#,
            #"{"data":[],"has_more":true,"next_page":"same"}"#,
            #"{"data":[{"results":[{"amount":{"value":1,"currency":"USD"}},{"amount":{"value":1,"currency":"EUR"}}]}]}"#
        ] {
            let http = FakeHTTP([("/organization/costs", 200, body)])
            await #expect(throws: FetchError.self) { try await OpenAIAPI.fetch(context(http)) }
            #expect(http.requests.count <= 2)
        }
    }

    @Test func codexCanReturnOnlyTheNewMap() throws {
        let reply = try json(#"{"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":26}}}}"#)
        let snapshot = try ChatGPT.parseCodex(reply, now: now)
        #expect(isClose(snapshot.windows.first?.remainingFraction, 0.74))
    }

    @Test func unrelatedMuseRowsAreIgnored() throws {
        let body = "0:{\"success\":true}\n" + #"1:{"success":true,"subscription":{"usage":{"percentUsed":32}}}"#
        #expect(isClose(try Muse.parse(body, now: now).windows.first?.usedFraction, 0.32))
    }

    @Test func invalidNumericInputsNeverTrap() throws {
        #expect(Format.percent(.infinity) == "—")
        #expect(JSON.number(1e260).date == nil)
        #expect(Format.countdown(to: Date(timeIntervalSince1970: 1e240), now: now) == "—")
        #expect(LimitWindow.lasting(1e240, id: "odd", used: 0.5, resetsAt: nil).kind == .other)
        let retry = HTTPResponse(status: 429, headers: ["Retry-After": "inf"], body: Data())
        #expect(throws: FetchError.rateLimited(until: nil)) { try retry.checked() }
    }

    @Test func repeatedIdentifiersDoNotBreakTheDashboard() throws {
        let first = Account(serviceID: "nous", connectorID: "hermes")
        let list = Account.list(from: try JSONEncoder().encode([first, first]))
        #expect(!list.isWhole && list.accounts == [first])
    }

    @Test func permissionsAreNotAnExpiredKey() async throws {
        let http = FakeHTTP([("/user/subscription", 401, #"{"detail":{"message":"missing user_read"}}"#)])
        do {
            _ = try await ElevenLabs.fetch(context(http))
            Issue.record("Unexpectedly accepted a restricted key")
        } catch FetchError.forbidden(let message) {
            #expect(message.contains("User"))
        }
    }
}
