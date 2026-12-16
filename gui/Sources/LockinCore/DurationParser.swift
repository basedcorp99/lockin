import Foundation

public enum DurationParseError: LocalizedError, Equatable {
    case empty
    case invalidSyntax(String)
    case belowMinimum
    case overflow

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "Duration is required (for example 45m or 1h30m)."
        case .invalidSyntax(let value):
            return "Duration \"\(value)\" must use Go units (for example 90m or 1h30m)."
        case .belowMinimum:
            return "Duration must be at least 1s."
        case .overflow:
            return "Duration overflows maximum supported range."
        }
    }
}

public enum GoDuration {
    private static let unitNanoseconds: [String: Int64] = [
        "ns": 1,
        "us": 1_000,
        "µs": 1_000,
        "μs": 1_000,
        "ms": 1_000_000,
        "s": 1_000_000_000,
        "m": 60 * 1_000_000_000,
        "h": 3_600 * 1_000_000_000
    ]

    /// Parses Go's `time.ParseDuration` syntax (e.g. `30s`, `90m`, `1h30m`, `1.5h`)
    /// returning nanoseconds as `Int64`, enforcing lockin's >= 1s minimum.
    public static func parseNanoseconds(_ raw: String, minimumSeconds: Int64 = 1) throws -> Int64 {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw DurationParseError.empty }
        if s == "0" {
            throw DurationParseError.belowMinimum
        }

        var idx = s.startIndex
        var negative = false
        if s[idx] == "-" || s[idx] == "+" {
            negative = (s[idx] == "-")
            idx = s.index(after: idx)
        }
        if negative {
            throw DurationParseError.belowMinimum
        }
        if idx == s.endIndex {
            throw DurationParseError.invalidSyntax(raw)
        }

        var total: Double = 0
        var parsedAny = false

        while idx < s.endIndex {
            let numStart = idx
            var sawDigit = false
            while idx < s.endIndex && s[idx].isASCII && s[idx].isNumber {
                sawDigit = true
                idx = s.index(after: idx)
            }
            if idx < s.endIndex && s[idx] == "." {
                idx = s.index(after: idx)
                while idx < s.endIndex && s[idx].isASCII && s[idx].isNumber {
                    sawDigit = true
                    idx = s.index(after: idx)
                }
            }
            guard sawDigit else {
                throw DurationParseError.invalidSyntax(raw)
            }
            guard let num = Double(s[numStart..<idx]), num.isFinite else {
                throw DurationParseError.invalidSyntax(raw)
            }

            let unitStart = idx
            while idx < s.endIndex && !(s[idx].isASCII && s[idx].isNumber) && s[idx] != "." {
                idx = s.index(after: idx)
            }
            let unit = String(s[unitStart..<idx])
            guard let mult = unitNanoseconds[unit] else {
                throw DurationParseError.invalidSyntax(raw)
            }

            let contribution = num * Double(mult)
            if !contribution.isFinite || contribution > Double(Int64.max) || (total + contribution) > Double(Int64.max - 1024) {
                throw DurationParseError.overflow
            }
            total += contribution
            parsedAny = true
        }

        guard parsedAny else {
            throw DurationParseError.invalidSyntax(raw)
        }

        let ns = Int64(total.rounded(.towardZero))
        let minNS = minimumSeconds * 1_000_000_000
        if ns < minNS {
            throw DurationParseError.belowMinimum
        }
        return ns
    }

    public static func parseTimeInterval(_ raw: String, minimumSeconds: Int64 = 1) throws -> TimeInterval {
        let ns = try parseNanoseconds(raw, minimumSeconds: minimumSeconds)
        return Double(ns) / 1_000_000_000.0
    }

    /// Formats remaining seconds into crisp tabular countdown strings like `1:23:45` or `14:08`.
    public static func formatCountdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    /// Compact label suitable for the macOS menu bar.
    public static func formatMenuBar(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h >= 10 {
            return "\(h)h"
        }
        if h > 0 {
            return String(format: "%dh %02dm", h, m)
        }
        return String(format: "%02d:%02d", m, s)
    }

    /// Human-readable short duration matching lockin CLI (`1h30m`, `45m`, `3m`).
    public static func formatShort(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total == 0 { return "0s" }
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 && m == 0 && s == 0 { return "\(h)h" }
        if h == 0 && m > 0 && s == 0 { return "\(m)m" }
        var out = ""
        if h > 0 { out += "\(h)h" }
        if m > 0 { out += "\(m)m" }
        if s > 0 { out += "\(s)s" }
        return out
    }
}
