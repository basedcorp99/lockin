import Foundation
import Darwin

public enum HostKind: String, Sendable {
    case domain = "Domain"
    case ipv4 = "IPv4"
    case ipv6 = "IPv6"
    case cidr = "CIDR"

    public var badgeLabel: String {
        switch self {
        case .domain: return "Domain (+www)"
        case .ipv4: return "IPv4"
        case .ipv6: return "IPv6"
        case .cidr: return "CIDR"
        }
    }
}

public enum LockinValidator {
    public static let orderedWeekdays = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    public static let weekdayLabels: [String: String] = [
        "mon": "Mon", "tue": "Tue", "wed": "Wed", "thu": "Thu",
        "fri": "Fri", "sat": "Sat", "sun": "Sun"
    ]
    public static let weekdayShort: [String: String] = [
        "mon": "M", "tue": "T", "wed": "W", "thu": "T",
        "fri": "F", "sat": "S", "sun": "S"
    ]

    public static func classifyHost(_ host: String) -> HostKind {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("/") {
            return .cidr
        }
        if isIPv4(trimmed) {
            return .ipv4
        }
        if isIPv6(trimmed) {
            return .ipv6
        }
        return .domain
    }

    public static func isIPv4(_ s: String) -> Bool {
        var addr = in_addr()
        return s.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }

    public static func isIPv6(_ s: String) -> Bool {
        guard !s.contains("%") else { return false }
        var addr = in6_addr()
        return s.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }

    public static func isCIDR(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let prefixLen = Int(parts[1]), prefixLen >= 0 else { return false }
        let ip = String(parts[0])
        if isIPv4(ip) {
            return prefixLen <= 32
        }
        if isIPv6(ip) {
            return prefixLen <= 128
        }
        return false
    }

    /// Mirrors Go's `normalizeHost` for instant UI feedback before saving.
    public static func normalizeHost(_ raw: String) -> Result<String, ValidationError> {
        guard !raw.isEmpty, raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return .failure(.message("Host \"\(raw)\" is empty or has surrounding whitespace."))
        }
        if raw.contains("/") {
            if isCIDR(raw) {
                return .success(raw)
            }
            return .failure(.message("Host \"\(raw)\" is not a valid CIDR."))
        }
        if raw.contains("%") {
            return .failure(.message("Host \"\(raw)\": scoped IP addresses are unsupported."))
        }
        if isIPv4(raw) || isIPv6(raw) {
            return .success(raw.lowercased())
        }

        var host = raw.lowercased()
        if host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty && host.count <= 253 else {
            return .failure(.message("Host must be an ASCII DNS name, IP address, or CIDR."))
        }
        var allNumeric = true
        for label in host.split(separator: ".", omittingEmptySubsequences: false) {
            if label.isEmpty || label.count > 63 || label.first == "-" || label.last == "-" {
                return .failure(.message("Invalid DNS label in \"\(host)\"."))
            }
            for ch in label.unicodeScalars {
                let v = ch.value
                let isDigit = (v >= 48 && v <= 57)
                let isLower = (v >= 97 && v <= 122)
                let isHyphen = (v == 45)
                if !isDigit { allNumeric = false }
                if !(isLower || isDigit || isHyphen) {
                    return .failure(.message("Host \"\(raw)\" must be an ASCII DNS name, IP, or CIDR (no URLs, paths, ports, or wildcards)."))
                }
            }
        }
        if allNumeric {
            return .failure(.message("Host \"\(raw)\" is not a valid IP address."))
        }
        return .success(host)
    }

    public static func normalizedUniqueHosts(_ hosts: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for host in hosts {
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normalized: String
            switch normalizeHost(trimmed) {
            case .success(let value): normalized = value
            case .failure: normalized = trimmed.lowercased()
            }
            if !seen.contains(normalized) {
                seen.insert(normalized)
                result.append(normalized)
            }
        }
        return result
    }

    /// Parses `HH:MM` or `HH:MM:SS` into seconds since midnight, matching Go's `parseClock`.
    public static func parseClock(_ value: String) -> Int? {
        guard value.count == 5 || value.count == 8 else { return nil }
        let chars = Array(value)
        for (i, c) in chars.enumerated() {
            if i == 2 || i == 5 {
                if c != ":" { return nil }
            } else if !(c.isASCII && c.isNumber) {
                return nil
            }
        }
        guard let hour = Int(String(chars[0...1])),
              let minute = Int(String(chars[3...4])) else { return nil }
        let second: Int
        if chars.count == 8 {
            guard let s = Int(String(chars[6...7])) else { return nil }
            second = s
        } else {
            second = 0
        }
        guard hour <= 23 && minute <= 59 && second <= 59 else { return nil }
        return hour * 3600 + minute * 60 + second
    }

    public static func isValidScheduleID(_ id: String) -> Bool {
        guard !id.isEmpty && id.count <= 64 else { return false }
        let scalars = Array(id.unicodeScalars)
        guard let first = scalars.first else { return false }
        let isAlphaNum: (UnicodeScalar) -> Bool = { s in
            (s.value >= 48 && s.value <= 57) ||
            (s.value >= 65 && s.value <= 90) ||
            (s.value >= 97 && s.value <= 122)
        }
        guard isAlphaNum(first) else { return false }
        return scalars.allSatisfy { isAlphaNum($0) || $0 == "_" || $0 == "-" }
    }

    public static func validateSchedule(_ schedule: Schedule) -> [String] {
        var issues: [String] = []
        if !isValidScheduleID(schedule.id) {
            issues.append("ID must be 1–64 ASCII letters, digits, underscores, or hyphens, starting with a letter or digit.")
        }
        if schedule.isOneTime {
            if !(schedule.days ?? []).isEmpty || !(schedule.start ?? "").isEmpty || !(schedule.end ?? "").isEmpty {
                issues.append("Schedule \"\(schedule.id)\": one-time from/until cannot be combined with days/start/end.")
            }
            let fromDate = RFC3339Date.parse(schedule.from ?? "")
            let untilDate = RFC3339Date.parse(schedule.until ?? "")
            if fromDate == nil {
                issues.append("Schedule \"\(schedule.id)\": from must be an RFC3339 timestamp with offset.")
            }
            if untilDate == nil {
                issues.append("Schedule \"\(schedule.id)\": until must be an RFC3339 timestamp with offset.")
            }
            if let f = fromDate, let u = untilDate, !(u > f) {
                issues.append("Schedule \"\(schedule.id)\": until must be after from.")
            }
        } else {
            let days = schedule.days ?? []
            if days.isEmpty {
                issues.append("Schedule \"\(schedule.id)\": select at least one weekday.")
            }
            var seen = Set<String>()
            for d in days {
                if !orderedWeekdays.contains(d) {
                    issues.append("Schedule \"\(schedule.id)\": invalid weekday \"\(d)\".")
                }
                if seen.contains(d) {
                    issues.append("Schedule \"\(schedule.id)\": duplicate weekday \"\(d)\".")
                }
                seen.insert(d)
            }
            if parseClock(schedule.start ?? "") == nil {
                issues.append("Schedule \"\(schedule.id)\": start must be HH:MM or HH:MM:SS.")
            }
            if parseClock(schedule.end ?? "") == nil {
                issues.append("Schedule \"\(schedule.id)\": end must be HH:MM or HH:MM:SS.")
            }
        }
        return issues
    }

    public static func validateConfig(_ cfg: LockinConfig) -> [String] {
        var issues: [String] = []
        if cfg.mode != "blocklist" && cfg.mode != "allowlist" {
            issues.append("Mode must be blocklist or allowlist.")
        }
        if cfg.mode == "blocklist" && cfg.hosts.isEmpty {
            issues.append("Blocklist mode requires at least one host.")
        }
        for (i, host) in cfg.hosts.enumerated() {
            if case .failure(let err) = normalizeHost(host) {
                issues.append("hosts[\(i)]: \(err.localizedDescription)")
            }
        }
        if let pf = cfg.domainPF {
            if cfg.mode != "blocklist" {
                issues.append("domain_pf is only available in blocklist mode.")
            }
            for (i, host) in pf.excludeList.enumerated() {
                switch normalizeHost(host) {
                case .failure(let err):
                    issues.append("domain_pf.exclude[\(i)]: \(err.localizedDescription)")
                case .success(let normalized):
                    if classifyHost(normalized) != .domain {
                        issues.append("domain_pf.exclude[\(i)]: \"\(host)\" is not a DNS name.")
                    }
                }
            }
        }
        if let tz = cfg.timezone, !tz.isEmpty, tz != "Local" {
            if TimeZone(identifier: tz) == nil {
                issues.append("Unknown IANA timezone \"\(tz)\".")
            }
        }
        if let alerts = cfg.alerts {
            if let interval = alerts.interval, !interval.isEmpty {
                do {
                    let secs = try GoDuration.parseTimeInterval(interval, minimumSeconds: 60)
                    if secs > 24 * 3600 {
                        issues.append("alerts.interval must be between 1m and 24h.")
                    }
                } catch {
                    issues.append("alerts.interval must be between 1m and 24h.")
                }
            }
            if let dur = alerts.sessionDuration, !dur.isEmpty {
                do {
                    _ = try GoDuration.parseNanoseconds(dur)
                } catch {
                    issues.append("alerts.session_duration: \(error.localizedDescription)")
                }
            }
            if let msg = alerts.message, !msg.isEmpty {
                let hasControl = msg.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
                if msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || msg.count > 500 || hasControl {
                    issues.append("alerts.message must contain 1–500 characters without control characters.")
                }
            }
        }
        var ids = Set<String>()
        for s in cfg.scheduleList {
            issues.append(contentsOf: validateSchedule(s))
            if ids.contains(s.id) {
                issues.append("Duplicate schedule ID \"\(s.id)\".")
            }
            ids.insert(s.id)
        }
        return issues
    }
}

public enum ValidationError: LocalizedError, Equatable {
    case message(String)
    public var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}
