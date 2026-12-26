import Foundation

/// A lenient JSON value. The services change their answers without notice, so the
/// parsers look fields up one by one and tolerate the ones that are missing.
public enum JSON: Sendable, Equatable {
    case object([String: JSON])
    case array([JSON])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    public init(data: Data) throws {
        do {
            self = try JSONDecoder().decode(JSON.self, from: data)
        } catch {
            throw FetchError.badFormat("ответ не похож на JSON")
        }
    }

    public subscript(key: String) -> JSON {
        if case .object(let fields) = self { return fields[key] ?? .null }
        return .null
    }

    public subscript(index: Int) -> JSON {
        if case .array(let items) = self, items.indices.contains(index) { return items[index] }
        return .null
    }

    /// The first of the keys that holds something other than null.
    public func first(_ keys: String...) -> JSON {
        for key in keys where !self[key].isNull { return self[key] }
        return .null
    }

    public var isNull: Bool { self == .null }

    public var array: [JSON] {
        if case .array(let items) = self { return items }
        return []
    }

    public var object: [String: JSON] {
        if case .object(let fields) = self { return fields }
        return [:]
    }

    public var string: String? {
        switch self {
        case .string(let value): return value.isEmpty ? nil : value
        case .number(let value):
            return value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
        default: return nil
        }
    }

    /// Numbers also arrive as strings ("110.00"), so both are read.
    public var double: Double? {
        switch self {
        case .number(let value): return value.isFinite ? value : nil
        case .string(let value):
            guard let parsed = Double(value.trimmingCharacters(in: .whitespaces)), parsed.isFinite else { return nil }
            return parsed
        default: return nil
        }
    }

    public var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// Reads ISO 8601 text, seconds since 1970, and milliseconds since 1970.
    public var date: Date? {
        if let number = double, number > 0 {
            let seconds = number > 100_000_000_000 ? number / 1000 : number
            guard seconds < 253_402_300_800 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        if case .string(let text) = self { return ISODate.parse(text) }
        return nil
    }
}

extension JSON: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSON].self))
        }
    }
}

public enum ISODate {
    /// ISO8601DateFormatter does not accept every number of fraction digits, and the
    /// services send from zero to nine of them, so the fraction is read separately.
    public static func parse(_ text: String) -> Date? {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 10 else { return nil }
        var fraction = 0.0
        if let dot = trimmed.firstIndex(of: ".") {
            let digits = trimmed[trimmed.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
            fraction = Double("0." + digits) ?? 0
            trimmed.removeSubrange(dot..<digits.endIndex)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        for candidate in [trimmed, trimmed + "Z", trimmed.replacingOccurrences(of: " ", with: "T") + "Z", trimmed + "T00:00:00Z"] {
            if let date = formatter.date(from: candidate) { return date.addingTimeInterval(fraction) }
        }
        return nil
    }
}
