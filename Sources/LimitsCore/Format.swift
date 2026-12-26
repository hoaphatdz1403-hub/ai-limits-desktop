import Foundation

/// Russian text for amounts and times. It is written by hand because the app shows
/// short forms ("2 дн 4 ч") that the system formatters do not offer.
public enum Format {
    static let space = "\u{00A0}"

    public static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite else { return "—" }
        let value = min(1, max(0, fraction)) * 100
        // A nearly spent limit must not read as an empty one, nor a barely used one as full.
        let shown: Int
        if value > 0 && value < 1 { shown = 1 } else if value > 99 && value < 100 { shown = 99 } else { shown = Int(value.rounded()) }
        return "\(shown)\(space)%"
    }

    public static func amount(_ value: Double, _ unit: Unit) -> String {
        switch unit {
        case .percent: return percent(value)
        case .money(let code):
            let number = decimal(abs(value), digits: 2)
            let sign = value < 0 ? "−" : ""
            switch code.uppercased() {
            case "USD": return "\(sign)$\(number)"
            case "CNY": return "\(sign)¥\(number)"
            case "EUR": return "\(sign)€\(number)"
            default: return "\(sign)\(number)\(space)\(code.uppercased())"
            }
        case .credits: return short(value) + space + "кр."
        case .characters: return short(value) + space + "симв."
        case .tokens: return short(value) + space + "ток."
        case .requests: return short(value) + space + "запр."
        }
    }

    /// 950, 12 400, 1,2 млн
    public static func short(_ value: Double) -> String {
        let size = abs(value)
        if size >= 1e9 { return decimal(value / 1e9, digits: 1, trim: true) + space + "млрд" }
        if size >= 1e6 { return decimal(value / 1e6, digits: 1, trim: true) + space + "млн" }
        if size >= 100 || value == value.rounded() { return decimal(value, digits: 0) }
        return decimal(value, digits: 2, trim: true)
    }

    static func decimal(_ value: Double, digits: Int, trim: Bool = false) -> String {
        var text = String(format: "%.\(digits)f", abs(value))
        var fraction = ""
        if let dot = text.firstIndex(of: ".") {
            fraction = String(text[text.index(after: dot)...])
            text = String(text[..<dot])
        }
        if trim { while fraction.hasSuffix("0") { fraction.removeLast() } }
        var grouped = ""
        for (offset, digit) in text.reversed().enumerated() {
            if offset > 0 && offset % 3 == 0 && text.count > 4 { grouped.append(space) }
            grouped.append(digit)
        }
        let whole = String(grouped.reversed())
        let isZero = whole.allSatisfy { $0 == "0" } && fraction.allSatisfy { $0 == "0" }
        return (value < 0 && !isZero ? "−" : "") + whole + (fraction.isEmpty ? "" : "," + fraction)
    }

    /// Time left until a reset: "2 дн 4 ч", "3 ч 12 мин", "8 мин".
    public static func countdown(to date: Date, now: Date) -> String {
        guard let minutes = Int(exactly: (date.timeIntervalSince(now) / 60).rounded(.up)) else { return "—" }
        if minutes <= 0 { return "сейчас" }
        let days = minutes / 1440, hours = minutes % 1440 / 60, rest = minutes % 60
        if days > 0 { return hours > 0 ? "\(days)\(space)дн \(hours)\(space)ч" : "\(days)\(space)дн" }
        if hours > 0 { return rest > 0 ? "\(hours)\(space)ч \(rest)\(space)мин" : "\(hours)\(space)ч" }
        return "\(rest)\(space)мин"
    }

    public static func reset(_ date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let left = countdown(to: date, now: now)
        return left == "сейчас" ? "сбрасывается сейчас" : "сброс через \(left)"
    }

    /// How old the shown data is.
    public static func age(of date: Date, now: Date) -> String {
        guard let minutes = Int(exactly: (now.timeIntervalSince(date) / 60).rounded(.towardZero)) else { return "—" }
        if minutes < 1 { return "только что" }
        if minutes < 60 { return "\(minutes)\(space)мин назад" }
        if minutes < 1440 { return "\(minutes / 60)\(space)ч назад" }
        return "\(minutes / 1440)\(space)дн назад"
    }
}
