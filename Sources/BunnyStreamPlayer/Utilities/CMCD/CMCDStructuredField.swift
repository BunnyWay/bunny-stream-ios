import Foundation

/// A value in a CMCD key-value pair, serialized per RFC 8941 (Structured Field Values for HTTP),
/// which CTA-5004 (CMCD) uses for every transmission mode.
enum CMCDValue: Equatable {
    /// Integer, at most 15 digits (RFC 8941 §3.3.1).
    case integer(Int64)
    /// Decimal, at most 12 integer digits and rounded to 3 fractional digits (§3.3.2).
    case decimal(Double)
    /// Quoted string of printable ASCII (§3.3.3). Characters outside 0x20–0x7E are dropped.
    case string(String)
    /// Bare token, e.g. `h`, `v` or `ps` (§3.3.4). Must start with a letter or `*`.
    case token(String)
    /// Boolean (§3.3.6). In a CMCD payload `true` is sent as the bare key and `false` is omitted.
    case boolean(Bool)
    /// Inner list, e.g. `(3000 1500)` (§3.1.1).
    case innerList([CMCDValue])

    static func integer(_ value: Int) -> CMCDValue { .integer(Int64(value)) }

    /// The serialized bare item or inner list (no key).
    var serialized: String {
        switch self {
        case .integer(let value):
            return String(CMCDValue.clampInteger(value))
        case .decimal(let value):
            return CMCDValue.serializeDecimal(value)
        case .string(let value):
            return "\"" + CMCDValue.escape(value) + "\""
        case .token(let value):
            assert(CMCDValue.isValidToken(value), "Invalid RFC 8941 token: \(value)")
            return value
        case .boolean(let value):
            return value ? "?1" : "?0"
        case .innerList(let items):
            return "(" + items.map(\.serialized).joined(separator: " ") + ")"
        }
    }
}

/// Serializes CMCD key-value pairs as an RFC 8941 dictionary, which is the payload of a `CMCD`
/// query parameter, a `CMCD-*` header and each line of an event-mode beacon.
enum CMCDEncoder {
    /// Keys are sorted alphabetically (CTA-5004 recommends it to reduce fingerprinting surface).
    /// `true` booleans are sent as the bare key; `false` booleans are omitted, as CMCD requires.
    static func encode(_ pairs: [String: CMCDValue]) -> String {
        pairs.keys.sorted().compactMap { key -> String? in
            assert(isValidKey(key), "Invalid RFC 8941 key: \(key)")
            guard let value = pairs[key] else { return nil }
            switch value {
            case .boolean(true): return key
            case .boolean(false): return nil
            default: return "\(key)=\(value.serialized)"
            }
        }
        .joined(separator: ",")
    }

    /// `lcalpha / "*"` followed by `lcalpha / DIGIT / "_" / "-" / "." / "*"` (RFC 8941 §3.1.2).
    static func isValidKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first,
              ("a"..."z").contains(first) || first == "*" else { return false }
        return key.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || "_-.*".unicodeScalars.contains($0)
        }
    }
}

// MARK: - Serialization helpers

private extension CMCDValue {
    static let maxInteger: Int64 = 999_999_999_999_999

    static func clampInteger(_ value: Int64) -> Int64 {
        min(max(value, -maxInteger), maxInteger)
    }

    static func serializeDecimal(_ value: Double) -> String {
        guard value.isFinite else { return "0.0" }
        let limit = 999_999_999_999.999
        let rounded = (min(max(value, -limit), limit) * 1000).rounded(.toNearestOrEven) / 1000
        var text = String(format: "%.3f", rounded)
        // Drop trailing zeros but keep at least one fractional digit ("1.500" -> "1.5", "2.000" -> "2.0").
        while text.hasSuffix("0") && !text.hasSuffix(".0") { text.removeLast() }
        return text == "-0.0" ? "0.0" : text
    }

    static func escape(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars where (0x20...0x7E).contains(scalar.value) {
            if scalar == "\\" || scalar == "\"" { result.append("\\") }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    /// `( ALPHA / "*" ) *( tchar / ":" / "/" )` (RFC 8941 §3.3.4).
    static func isValidToken(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first, isAlpha(first) || first == "*" else { return false }
        let tchars = "!#$%&'*+-.^_`|~:/"
        return value.unicodeScalars.allSatisfy {
            isAlpha($0) || ("0"..."9").contains($0) || tchars.unicodeScalars.contains($0)
        }
    }

    static func isAlpha(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }
}
