import Foundation

// MARK: - RFC3339 / Go time.Time Helpers

public enum RFC3339Date {
    /// Parses Go's RFC3339Nano / RFC3339 timestamps, supporting 0 to 9 fractional digits
    /// and `Z` or `±HH:MM` offsets.
    public static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Normalize arbitrary fractional digits (1..9) to 3 digits so ISO8601DateFormatter
        // handles nanoseconds and microseconds reliably across macOS versions.
        if let normalized = normalizeFractionalSeconds(trimmed) {
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fmt.date(from: normalized) {
                return date
            }
        }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }

    public static func format(_ date: Date, timeZone: TimeZone = .current) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.timeZone = timeZone
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }

    /// Go serializes zero `time.Time` as `0001-01-01T00:00:00Z`.
    public static func isGoZero(_ date: Date?) -> Bool {
        guard let date else { return true }
        // Anything before year 1900 is treated as Go's zero time.
        return date.timeIntervalSince1970 < -2_208_988_800
    }

    private static func normalizeFractionalSeconds(_ s: String) -> String? {
        guard let dotIdx = s.firstIndex(of: ".") else { return nil }
        let afterDot = s.index(after: dotIdx)
        var tzStart = afterDot
        while tzStart < s.endIndex {
            let ch = s[tzStart]
            if ch == "Z" || ch == "z" || ch == "+" || ch == "-" {
                break
            }
            tzStart = s.index(after: tzStart)
        }
        guard tzStart < s.endIndex else { return nil }
        let frac = String(s[afterDot..<tzStart])
        guard !frac.isEmpty, frac.allSatisfy({ $0.isNumber }) else { return nil }
        let padded: String
        if frac.count >= 3 {
            padded = String(frac.prefix(3))
        } else {
            padded = frac + String(repeating: "0", count: 3 - frac.count)
        }
        return "\(s[..<dotIdx]).\(padded)\(s[tzStart...])"
    }
}

public enum LockinJSON {
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let str = try container.decode(String.self)
            guard let date = RFC3339Date.parse(str) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid RFC3339 timestamp: \(str)"
                )
            }
            return date
        }
        return decoder
    }

    public static func makeEncoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        if pretty {
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        } else {
            encoder.outputFormatting = [.withoutEscapingSlashes]
        }
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(RFC3339Date.format(date, timeZone: TimeZone(secondsFromGMT: 0)!))
        }
        return encoder
    }
}

// MARK: - Domain Config & State Models (exact Go schema parity)

public struct DomainPFConfig: Codable, Equatable, Hashable, Sendable {
    public var enabled: Bool
    public var exclude: [String]?

    public init(enabled: Bool = false, exclude: [String]? = nil) {
        self.enabled = enabled
        self.exclude = exclude
    }

    public var excludeList: [String] {
        exclude ?? []
    }

    enum CodingKeys: String, CodingKey {
        case enabled
        case exclude
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        if let exclude, !exclude.isEmpty {
            try container.encode(exclude, forKey: .exclude)
        }
    }
}

public struct Policy: Codable, Equatable, Hashable, Sendable {
    public var mode: String
    public var hosts: [String]
    public var domainPF: DomainPFConfig?

    public init(mode: String = "blocklist", hosts: [String] = [], domainPF: DomainPFConfig? = nil) {
        self.mode = mode
        self.hosts = hosts
        self.domainPF = domainPF
    }

    enum CodingKeys: String, CodingKey {
        case mode
        case hosts
        case domainPF = "domain_pf"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(String.self, forKey: .mode)
        hosts = try container.decodeIfPresent([String].self, forKey: .hosts) ?? []
        domainPF = try container.decodeIfPresent(DomainPFConfig.self, forKey: .domainPF)
    }
}

public struct AlertConfig: Codable, Equatable, Hashable, Sendable {
    public static let defaultInterval = "10m"
    public static let defaultSessionDuration = "1h"
    public static let defaultMessage = "Possible activity on a distracting site. Want to start a lock-in session?"

    public var enabled: Bool
    public var interval: String?
    public var message: String?
    public var sessionDuration: String?

    public init(
        enabled: Bool = false,
        interval: String? = AlertConfig.defaultInterval,
        message: String? = nil,
        sessionDuration: String? = AlertConfig.defaultSessionDuration
    ) {
        self.enabled = enabled
        self.interval = interval
        self.message = message
        self.sessionDuration = sessionDuration
    }

    enum CodingKeys: String, CodingKey {
        case enabled
        case interval
        case message
        case sessionDuration = "session_duration"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        if let interval, !interval.isEmpty {
            try container.encode(interval, forKey: .interval)
        }
        if let message, !message.isEmpty {
            try container.encode(message, forKey: .message)
        }
        if let sessionDuration, !sessionDuration.isEmpty {
            try container.encode(sessionDuration, forKey: .sessionDuration)
        }
    }
}

public struct Schedule: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var enabled: Bool?
    public var days: [String]?
    public var start: String?
    public var end: String?
    public var from: String?
    public var until: String?

    public init(
        id: String,
        enabled: Bool? = true,
        days: [String]? = nil,
        start: String? = nil,
        end: String? = nil,
        from: String? = nil,
        until: String? = nil
    ) {
        self.id = id
        self.enabled = enabled
        self.days = days
        self.start = start
        self.end = end
        self.from = from
        self.until = until
    }

    public var isEnabled: Bool {
        enabled ?? true
    }

    public var isOneTime: Bool {
        !(from ?? "").isEmpty || !(until ?? "").isEmpty
    }

    public var isOvernight: Bool {
        guard !isOneTime,
              let s = start, let e = end,
              let sSec = LockinValidator.parseClock(s),
              let eSec = LockinValidator.parseClock(e) else {
            return false
        }
        return eSec <= sSec
    }

    enum CodingKeys: String, CodingKey {
        case id
        case enabled
        case days
        case start
        case end
        case from
        case until
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        if let enabled {
            try container.encode(enabled, forKey: .enabled)
        }
        if isOneTime {
            if let from, !from.isEmpty {
                try container.encode(from, forKey: .from)
            }
            if let until, !until.isEmpty {
                try container.encode(until, forKey: .until)
            }
        } else {
            if let days, !days.isEmpty {
                try container.encode(days, forKey: .days)
            }
            if let start, !start.isEmpty {
                try container.encode(start, forKey: .start)
            }
            if let end, !end.isEmpty {
                try container.encode(end, forKey: .end)
            }
        }
    }
}

public struct LockinConfig: Codable, Equatable, Hashable, Sendable {
    public var mode: String
    public var hosts: [String]
    public var domainPF: DomainPFConfig?
    public var timezone: String?
    public var schedules: [Schedule]?
    public var alerts: AlertConfig?

    public init(
        mode: String = "blocklist",
        hosts: [String] = ["example.com"],
        domainPF: DomainPFConfig? = nil,
        timezone: String? = "Local",
        schedules: [Schedule]? = [],
        alerts: AlertConfig? = AlertConfig()
    ) {
        self.mode = mode
        self.hosts = hosts
        self.domainPF = domainPF
        self.timezone = timezone
        self.schedules = schedules
        self.alerts = alerts
    }

    public var scheduleList: [Schedule] {
        schedules ?? []
    }

    enum CodingKeys: String, CodingKey {
        case mode
        case hosts
        case domainPF = "domain_pf"
        case timezone
        case schedules
        case alerts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(String.self, forKey: .mode)
        hosts = try container.decodeIfPresent([String].self, forKey: .hosts) ?? []
        domainPF = try container.decodeIfPresent(DomainPFConfig.self, forKey: .domainPF)
        timezone = try container.decodeIfPresent(String.self, forKey: .timezone)
        schedules = try container.decodeIfPresent([Schedule].self, forKey: .schedules)
        alerts = try container.decodeIfPresent(AlertConfig.self, forKey: .alerts)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mode, forKey: .mode)
        try container.encode(hosts, forKey: .hosts)
        // Go rejects domain_pf when mode is allowlist.
        if mode == "blocklist", let domainPF {
            try container.encode(domainPF, forKey: .domainPF)
        }
        if let timezone, !timezone.isEmpty {
            try container.encode(timezone, forKey: .timezone)
        }
        if let schedules {
            try container.encode(schedules, forKey: .schedules)
        }
        if let alerts {
            try container.encode(alerts, forKey: .alerts)
        }
    }

    /// Produces a normalized copy for equality comparison with the daemon's accepted config.
    public func normalizedForComparison() -> LockinConfig {
        var copy = self
        copy.hosts = LockinValidator.normalizedUniqueHosts(hosts)
        if copy.mode == "allowlist" {
            copy.domainPF = nil
        } else if let pf = copy.domainPF {
            let excludes = LockinValidator.normalizedUniqueHosts(pf.excludeList)
            if !pf.enabled && excludes.isEmpty {
                copy.domainPF = nil
            } else {
                copy.domainPF = DomainPFConfig(enabled: pf.enabled, exclude: excludes.isEmpty ? nil : excludes)
            }
        }
        if copy.timezone == nil || copy.timezone == "" {
            copy.timezone = "Local"
        }
        copy.schedules = (copy.schedules ?? []).map { s in
            var sc = s
            sc.enabled = sc.isEnabled
            return sc
        }
        if let alerts = copy.alerts {
            let interval = (alerts.interval?.isEmpty == false) ? alerts.interval : AlertConfig.defaultInterval
            let dur = (alerts.sessionDuration?.isEmpty == false) ? alerts.sessionDuration : AlertConfig.defaultSessionDuration
            let msg = (alerts.message?.isEmpty == false) ? alerts.message : AlertConfig.defaultMessage
            if !alerts.enabled && interval == AlertConfig.defaultInterval && dur == AlertConfig.defaultSessionDuration && msg == AlertConfig.defaultMessage {
                copy.alerts = nil
            } else {
                copy.alerts = AlertConfig(enabled: alerts.enabled, interval: interval, message: msg, sessionDuration: dur)
            }
        }
        return copy
    }
}

public struct Session: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: String
    public var policy: Policy
    public var start: Date
    public var end: Date
    public var breakUsed: Bool
    public var breakUntil: Date?

    public init(
        id: String,
        kind: String,
        policy: Policy,
        start: Date,
        end: Date,
        breakUsed: Bool,
        breakUntil: Date?
    ) {
        self.id = id
        self.kind = kind
        self.policy = policy
        self.start = start
        self.end = end
        self.breakUsed = breakUsed
        self.breakUntil = breakUntil
    }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case policy
        case start
        case end
        case breakUsed = "break_used"
        case breakUntil = "break_until"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(String.self, forKey: .kind)
        policy = try container.decode(Policy.self, forKey: .policy)
        start = try container.decode(Date.self, forKey: .start)
        end = try container.decode(Date.self, forKey: .end)
        breakUsed = try container.decodeIfPresent(Bool.self, forKey: .breakUsed) ?? false
        let rawBreak = try container.decodeIfPresent(Date.self, forKey: .breakUntil)
        breakUntil = RFC3339Date.isGoZero(rawBreak) ? nil : rawBreak
    }

    public func isOnBreak(at now: Date) -> Bool {
        guard let breakUntil else { return false }
        return now < breakUntil
    }

    public var displayName: String {
        if kind == "manual" {
            return "Manual Lock-in"
        }
        // Schedule session IDs have form "schedule:<id>:<date|once>"
        let parts = id.split(separator: ":")
        if parts.count >= 2 && parts[0] == "schedule" {
            return "Schedule: \(parts[1])"
        }
        return "Scheduled Lock-in"
    }
}

public struct LockinState: Codable, Equatable, Sendable {
    public var config: LockinConfig
    public var sessions: [Session]
    public var occurrences: [String: Date]?
    public var alertsIgnoredUntil: Date?

    public init(
        config: LockinConfig = LockinConfig(),
        sessions: [Session] = [],
        occurrences: [String: Date]? = nil,
        alertsIgnoredUntil: Date? = nil
    ) {
        self.config = config
        self.sessions = sessions
        self.occurrences = occurrences
        self.alertsIgnoredUntil = alertsIgnoredUntil
    }

    enum CodingKeys: String, CodingKey {
        case config
        case sessions
        case occurrences
        case alertsIgnoredUntil = "alerts_ignored_until"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        config = try container.decode(LockinConfig.self, forKey: .config)
        sessions = try container.decodeIfPresent([Session].self, forKey: .sessions) ?? []
        occurrences = try container.decodeIfPresent([String: Date].self, forKey: .occurrences)
        let ignored = try container.decodeIfPresent(Date.self, forKey: .alertsIgnoredUntil)
        alertsIgnoredUntil = RFC3339Date.isGoZero(ignored) ? nil : ignored
    }
}

public struct AlertStatus: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var pending: Bool
    public var permission: String
    public var lastCheck: Date?
    public var nextCheck: Date?
    public var ignoredUntil: Date?
    public var lastError: String?
    public var deliveryError: String?
    public var lastMatch: Bool?

    enum CodingKeys: String, CodingKey {
        case enabled
        case pending
        case permission
        case lastCheck = "last_check"
        case nextCheck = "next_check"
        case ignoredUntil = "ignored_until"
        case lastError = "last_error"
        case deliveryError = "delivery_error"
        case lastMatch = "last_match"
    }
}

public struct AlertOffer: Codable, Equatable, Sendable {
    public var id: String
    public var message: String
    public var duration: String
    public var label: String
}

public struct DaemonRequest: Codable, Sendable {
    public var command: String
    public var duration: Int64?
    public var config: LockinConfig?

    public init(command: String, duration: Int64? = nil, config: LockinConfig? = nil) {
        self.command = command
        self.duration = duration
        self.config = config
    }
}

public struct DaemonResponse: Codable, Equatable, Sendable {
    public var error: String?
    public var enforcementError: String?
    public var state: LockinState
    public var now: Date
    public var alerts: AlertStatus?
    public var alert: AlertOffer?
    public var alertsEnabled: Bool
    public var alertsClear: Bool

    enum CodingKeys: String, CodingKey {
        case error
        case enforcementError = "enforcement_error"
        case state
        case now
        case alerts
        case alert
        case alertsEnabled = "alerts_enabled"
        case alertsClear = "alerts_clear"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        enforcementError = try container.decodeIfPresent(String.self, forKey: .enforcementError)
        state = try container.decodeIfPresent(LockinState.self, forKey: .state) ?? LockinState()
        now = try container.decodeIfPresent(Date.self, forKey: .now) ?? Date()
        alerts = try container.decodeIfPresent(AlertStatus.self, forKey: .alerts)
        alert = try container.decodeIfPresent(AlertOffer.self, forKey: .alert)
        alertsEnabled = try container.decodeIfPresent(Bool.self, forKey: .alertsEnabled) ?? false
        alertsClear = try container.decodeIfPresent(Bool.self, forKey: .alertsClear) ?? false
    }
}

public struct NativeNotificationStatus: Codable, Equatable, Sendable {
    public var permission: String?
    public var error: String?
}
