import Foundation
import Testing
@testable import LimitsCore

private let now = Date(timeIntervalSince1970: 1_798_140_000) // 2026-12-24 19:20 UTC
private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{00A0}", with: " ") }

@Suite struct FormatTests {
    @Test func percentNeverHidesTheEdges() {
        #expect(plain(Format.percent(0)) == "0 %")
        #expect(plain(Format.percent(0.002)) == "1 %")
        #expect(plain(Format.percent(0.5)) == "50 %")
        #expect(plain(Format.percent(0.998)) == "99 %")
        #expect(plain(Format.percent(1)) == "100 %")
    }

    @Test func countdown() {
        func left(_ seconds: Double) -> String? { plain(Format.countdown(to: now.addingTimeInterval(seconds), now: now)) }
        #expect(left(-5) == "сейчас")
        #expect(left(30) == "1 мин")
        #expect(left(3600) == "1 ч")
        #expect(left(3 * 3600 + 12 * 60) == "3 ч 12 мин")
        #expect(left(2 * 86400 + 4 * 3600) == "2 дн 4 ч")
        #expect(left(3 * 86400) == "3 дн")
    }

    @Test func money() {
        #expect(plain(Format.amount(12.4, .money("usd"))) == "$12,40")
        #expect(plain(Format.amount(-3.5, .money("CNY"))) == "−¥3,50")
        #expect(plain(Format.amount(12345.6, .money("USD"))) == "$12 345,60")
        #expect(plain(Format.amount(7, .money("GBP"))) == "7,00 GBP")
        #expect(plain(Format.amount(1_250_000, .tokens)) == "1,2 млн ток." || plain(Format.amount(1_250_000, .tokens)) == "1,3 млн ток.")
        #expect(plain(Format.amount(12_000, .credits)) == "12 000 кр.")
        #expect(plain(Format.amount(12.5, .credits)) == "12,5 кр.")
    }
}

@Suite struct JSONTests {
    @Test func readsDatesInEveryShape() throws {
        let json = try JSON(data: Data(#"{"a":"2026-07-03T00:30:00.282668+00:00","b":"2026-01-09T15:23:13.716839300Z","c":1766948068,"d":1766948068000,"e":"1790604800000","f":"2026-10-12","g":"","h":null,"i":0}"#.utf8))
        let a = try #require(json["a"].date)
        #expect(abs(a.timeIntervalSince1970 - 1_783_038_600.282668) < 0.001)
        #expect(json["b"].date != nil)
        #expect(json["c"].date == Date(timeIntervalSince1970: 1_766_948_068))
        #expect(json["d"].date == json["c"].date)
        #expect(json["e"].date == Date(timeIntervalSince1970: 1_790_604_800))
        #expect(json["f"].date != nil)
        #expect(json["g"].date == nil && json["h"].date == nil && json["i"].date == nil && json["z"].date == nil)
    }

    @Test func tellsNumbersFromTruth() throws {
        let json = try JSON(data: Data(#"{"yes":true,"one":1,"text":"1.50","bad":"abc"}"#.utf8))
        #expect(json["yes"].bool == true && json["yes"].double == nil)
        #expect(json["one"].double == 1 && json["one"].bool == nil)
        #expect(json["text"].double == 1.5 && json["bad"].double == nil)
        #expect(throws: FetchError.self) { try JSON(data: Data("<html>".utf8)) }
    }
}

@Suite struct SnapshotTests {
    @Test func aPassedResetIsNotShownAsFull() {
        let snapshot = Snapshot(windows: [.session(used: 0.9, resetsAt: now.addingTimeInterval(-60)),
                                          .weekly(used: 0.4, resetsAt: now.addingTimeInterval(3600))], fetchedAt: now)
        let current = snapshot.current(at: now)
        #expect(current.windows.map(\.isOutdated) == [true, false])
        #expect(current.tightest?.kind == .weekly)
        #expect(snapshot.current(at: now.addingTimeInterval(7200)).tightest == nil)
    }

    @Test func sideLimitsStayInTheBackground() {
        let extra = LimitWindow(id: "extra", kind: .session, title: "Сверх лимита", usedFraction: 1, isSide: true)
        let both = Snapshot(windows: [extra, .weekly(used: 0.2, resetsAt: nil)], fetchedAt: now)
        #expect(both.windows.map(\.id) == ["week", "extra"] && both.tightest?.id == "week")
        #expect(Snapshot(windows: [extra], fetchedAt: now).tightest?.id == "extra")
    }

    @Test func manualLimitKeepsWhatWasEnteredAfterTheReset() {
        let entry = ManualLimit(remaining: 30, limit: 100, unit: .percent, period: .week,
                                resetsAt: now.addingTimeInterval(-86400), enteredAt: now)
        let window = entry.snapshot(now: now.addingTimeInterval(60)).windows[0]
        #expect(abs(window.remainingFraction - 0.3) < 0.0001 && window.used == nil && window.limit == nil)
        #expect(window.resetsAt == now.addingTimeInterval(6 * 86400))
        #expect(entry.snapshot(now: now.addingTimeInterval(7 * 86400)).windows[0].remainingFraction == 1)
    }

    @Test func manualMonthKeepsItsDay() throws {
        let calendar = Calendar.current
        let january = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 31)))
        let march = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 5)))
        let entry = ManualLimit(remaining: 1, limit: 100, unit: .percent, period: .month, resetsAt: january, enteredAt: now)
        let reset = try #require(entry.snapshot(now: march).windows[0].resetsAt)
        #expect(calendar.component(.month, from: reset) == 3 && calendar.component(.day, from: reset) == 31)
    }

    @Test func accountListSurvivesOtherVersions() {
        let text = #"[{"id":"9B2F3C52-6E0B-4B43-9C1B-0B8A4B2F0A11","serviceID":"kimi","connectorID":"kimi-ai"},{"id":"9B2F3C52-6E0B-4B43-9C1B-0B8A4B2F0A12","serviceID":"hark","connectorID":"manual","label":"x","manual":{"unit":"bananas"},"new":1},{"id":7}]"#
        let list = Account.list(from: Data(text.utf8))
        #expect(list.accounts.map(\.serviceID) == ["kimi", "hark"] && list.accounts[0].label == "" && !list.isWhole)
        #expect(Account.list(from: Data("[]".utf8)).isWhole && !Account.list(from: Data("{".utf8)).isWhole)
    }

    @Test func manualLimitStartsOver() {
        let entry = ManualLimit(remaining: 3000, limit: 12000, unit: .credits, period: .month,
                                resetsAt: now.addingTimeInterval(86400), enteredAt: now)
        #expect(entry.snapshot(now: now).windows[0].remainingFraction == 0.25)
        let later = entry.snapshot(now: now.addingTimeInterval(80 * 86400)).windows[0]
        #expect(later.remainingFraction == 1)
        #expect(later.resetsAt! > now.addingTimeInterval(80 * 86400))
    }

    @Test func survivesSaving() throws {
        let snapshot = Snapshot(plan: "Plus", windows: [.weekly(used: 0.4, resetsAt: now)],
                                balances: [Balance(id: "a", title: "Баланс", amount: 1.5, unit: .money("USD"))], note: "x", fetchedAt: now)
        #expect(try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot)) == snapshot)
    }

    @Test func catalogHasNoDoubles() {
        #expect(Set(Catalog.services.map(\.id)).count == Catalog.services.count)
        for service in Catalog.services {
            #expect(!service.connectors.isEmpty, "\(service.name)")
            #expect(Set(service.connectors.map(\.id)).count == service.connectors.count, "\(service.name)")
        }
    }
}
