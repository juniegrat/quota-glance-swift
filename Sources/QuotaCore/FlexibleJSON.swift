import Foundation

enum JSONValue: Decodable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    var objectValue: [String: JSONValue]? {
        guard case let .object(value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case let .array(value) = self else { return nil }
        return value
    }

    var stringValue: String? {
        switch self {
        case let .string(value): value
        case let .number(value): String(value)
        default: nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case let .number(value): value
        case let .string(value): Double(value)
        default: nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case let .bool(value): value
        case let .string(value): Bool(value)
        default: nil
        }
    }

    func value(at path: [String]) -> JSONValue? {
        path.reduce(Optional(self)) { current, key in
            guard case let .object(object) = current else { return nil }
            return object[key]
        }
    }

    func string(at path: [String]) -> String? {
        value(at: path)?.stringValue
    }

    func double(at path: [String]) -> Double? {
        value(at: path)?.doubleValue
    }

    func bool(at path: [String]) -> Bool? {
        value(at: path)?.boolValue
    }

    func firstString(at paths: [[String]]) -> String? {
        paths.lazy.compactMap(string(at:)).first
    }

    func firstDouble(at paths: [[String]]) -> Double? {
        paths.lazy.compactMap(double(at:)).first
    }

    /// Money fields arrive as either JSON strings ("95.50") or JSON numbers, and both must survive
    /// the trip without binary-floating-point rounding, so they are always routed through
    /// `Decimal(string:)` rather than `Decimal(Double)`.
    var decimalValue: Decimal? {
        switch self {
        case let .string(value):
            Decimal(string: value, locale: Self.posixLocale)
        case let .number(value):
            Decimal(string: String(value), locale: Self.posixLocale)
        default:
            nil
        }
    }

    func decimal(at path: [String]) -> Decimal? {
        value(at: path)?.decimalValue
    }

    func firstDecimal(at paths: [[String]]) -> Decimal? {
        paths.lazy.compactMap(decimal(at:)).first
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
}

enum FlexibleDateParser {
    static func date(from value: JSONValue?, relativeTo now: Date = .now) -> Date? {
        guard let value else { return nil }
        if let number = value.doubleValue {
            if number > 10_000_000_000 {
                return Date(timeIntervalSince1970: number / 1000)
            }
            return Date(timeIntervalSince1970: number)
        }
        guard var string = value.stringValue else { return nil }

        // Foundation's ISO8601 parser accepts milliseconds but not arbitrary nanosecond precision.
        if let dot = string.firstIndex(of: "."), let zone = string[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let fractionalStart = string.index(after: dot)
            let digits = string[fractionalStart ..< zone]
            if digits.count > 3 {
                string.replaceSubrange(fractionalStart ..< zone, with: digits.prefix(3))
            }
        }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: string) { return date }

        if let duration = parseDuration(string) {
            return now.addingTimeInterval(duration)
        }
        return nil
    }

    static func duration(from value: JSONValue?) -> TimeInterval? {
        guard let value else { return nil }
        if let number = value.doubleValue { return number }
        guard let string = value.stringValue else { return nil }
        return parseDuration(string)
    }

    private static func parseDuration(_ raw: String) -> TimeInterval? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let seconds = Double(value) { return seconds }
        let units: [(suffix: String, multiplier: Double)] = [
            ("ms", 0.001), ("s", 1), ("m", 60), ("h", 3600), ("d", 86_400),
        ]
        for unit in units where value.hasSuffix(unit.suffix) {
            let number = value.dropLast(unit.suffix.count)
            if let parsed = Double(number) { return parsed * unit.multiplier }
        }
        return nil
    }
}
