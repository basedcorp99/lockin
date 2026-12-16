import XCTest
import Darwin
@testable import LockinCore

final class LockinCoreTests: XCTestCase {

    // MARK: - GoDuration Parsing & Formatting

    func testGoDurationParsing() throws {
        XCTAssertEqual(try GoDuration.parseNanoseconds("30s"), 30_000_000_000)
        XCTAssertEqual(try GoDuration.parseNanoseconds("90m"), 5_400_000_000_000)
        XCTAssertEqual(try GoDuration.parseNanoseconds("1h30m"), 5_400_000_000_000)
        XCTAssertEqual(try GoDuration.parseNanoseconds("1.5h"), 5_400_000_000_000)
        XCTAssertEqual(try GoDuration.parseNanoseconds("1h15m30s"), 4_530_000_000_000)
        XCTAssertEqual(try GoDuration.parseNanoseconds("1000ms"), 1_000_000_000)
        XCTAssertEqual(try GoDuration.parseNanoseconds("24h"), 86_400_000_000_000)

        XCTAssertThrowsError(try GoDuration.parseNanoseconds(""))
        XCTAssertThrowsError(try GoDuration.parseNanoseconds("0"))
        XCTAssertThrowsError(try GoDuration.parseNanoseconds("500ms"))
        XCTAssertThrowsError(try GoDuration.parseNanoseconds("-5m"))
        XCTAssertThrowsError(try GoDuration.parseNanoseconds("30"))
        XCTAssertThrowsError(try GoDuration.parseNanoseconds("1d"))
        XCTAssertThrowsError(try GoDuration.parseNanoseconds("999999999h"))
    }

    func testCountdownAndMenuBarFormatting() {
        XCTAssertEqual(GoDuration.formatCountdown(0), "00:00")
        XCTAssertEqual(GoDuration.formatCountdown(65), "01:05")
        XCTAssertEqual(GoDuration.formatCountdown(3661), "1:01:01")
        XCTAssertEqual(GoDuration.formatMenuBar(179), "02:59")
        XCTAssertEqual(GoDuration.formatMenuBar(5400), "1h 30m")
        XCTAssertEqual(GoDuration.formatShort(3600), "1h")
        XCTAssertEqual(GoDuration.formatShort(180), "3m")
        XCTAssertEqual(GoDuration.formatShort(5400), "1h30m")
    }

    // MARK: - RFC3339 & DaemonResponse JSON Decoding

    func testRFC3339Parsing() {
        XCTAssertNotNil(RFC3339Date.parse("2026-12-15T21:08:01.207106+01:00"))
        XCTAssertNotNil(RFC3339Date.parse("2026-12-15T21:08:01.123456789Z"))
        XCTAssertNotNil(RFC3339Date.parse("2026-12-15T21:08:01Z"))
        XCTAssertNotNil(RFC3339Date.parse("2026-12-15T21:08:01.5-05:00"))

        let goZero = RFC3339Date.parse("0001-01-01T00:00:00Z")
        XCTAssertNotNil(goZero)
        XCTAssertTrue(RFC3339Date.isGoZero(goZero))
        XCTAssertFalse(RFC3339Date.isGoZero(RFC3339Date.parse("2026-12-15T21:08:01Z")))
    }

    func testDecodeLiveDaemonResponseJSON() throws {
        let json = """
        {
          "state": {
            "config": {
              "mode": "blocklist",
              "hosts": ["youtube.com", "x.com"],
              "domain_pf": { "enabled": false },
              "timezone": "Local",
              "alerts": {
                "enabled": true,
                "interval": "10m",
                "message": "Possible activity on a distracting site.",
                "session_duration": "1h"
              }
            },
            "sessions": [
              {
                "id": "manual:1",
                "kind": "manual",
                "policy": { "mode": "blocklist", "hosts": ["youtube.com"] },
                "start": "2026-12-15T20:00:00.123456+01:00",
                "end": "2026-12-15T21:00:00.123456+01:00",
                "break_used": false,
                "break_until": "0001-01-01T00:00:00Z"
              }
            ]
          },
          "now": "2026-12-15T20:30:00.207106+01:00",
          "alerts": {
            "enabled": true,
            "pending": false,
            "permission": "authorized",
            "last_check": "2026-12-15T20:28:43.198232+01:00",
            "next_check": "2026-12-15T20:38:43.198232+01:00",
            "last_match": false
          },
          "alerts_enabled": true,
          "alerts_clear": true
        }
        """

        let response = try LockinJSON.makeDecoder().decode(DaemonResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.state.config.mode, "blocklist")
        XCTAssertEqual(response.state.config.hosts, ["youtube.com", "x.com"])
        XCTAssertEqual(response.state.sessions.count, 1)
        XCTAssertNil(response.state.sessions[0].breakUntil)
        XCTAssertEqual(response.alerts?.permission, "authorized")
        XCTAssertEqual(response.alerts?.lastMatch, false)
    }

    // MARK: - Config Validation & Allowlist domain_pf Omission

    func testHostValidationAndClassification() {
        XCTAssertEqual(try LockinValidator.normalizeHost("Example.COM.").get(), "example.com")
        XCTAssertEqual(try LockinValidator.normalizeHost("203.0.113.0/24").get(), "203.0.113.0/24")
        XCTAssertEqual(try LockinValidator.normalizeHost("2001:db8::/32").get(), "2001:db8::/32")
        XCTAssertEqual(LockinValidator.classifyHost("example.com"), .domain)
        XCTAssertEqual(LockinValidator.classifyHost("1.1.1.1"), .ipv4)
        XCTAssertEqual(LockinValidator.classifyHost("2001:db8::1"), .ipv6)
        XCTAssertEqual(LockinValidator.classifyHost("10.0.0.0/8"), .cidr)

        if case .success = LockinValidator.normalizeHost("https://example.com") {
            XCTFail("URL should be rejected")
        }
        if case .success = LockinValidator.normalizeHost("*.example.com") {
            XCTFail("Wildcard should be rejected")
        }
        if case .success = LockinValidator.normalizeHost("fe80::1%en0") {
            XCTFail("Scoped IPv6 should be rejected")
        }
    }

    func testAllowlistEncodingOmitsDomainPF() throws {
        let cfg = LockinConfig(
            mode: "allowlist",
            hosts: ["example.com"],
            domainPF: DomainPFConfig(enabled: true, exclude: ["a.com"]),
            timezone: "UTC",
            schedules: []
        )
        let data = try ConfigFileStore.encodePretty(cfg)
        let str = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(str.contains("domain_pf"), "allowlist JSON must omit domain_pf")
    }

    func testScheduleValidation() {
        let validWeekly = Schedule(id: "weekday-work", enabled: true, days: ["mon", "fri"], start: "09:00", end: "17:00")
        XCTAssertTrue(LockinValidator.validateSchedule(validWeekly).isEmpty)
        XCTAssertFalse(validWeekly.isOvernight)

        let overnight = Schedule(id: "night-lock", enabled: true, days: ["sun"], start: "22:30", end: "07:00")
        XCTAssertTrue(LockinValidator.validateSchedule(overnight).isEmpty)
        XCTAssertTrue(overnight.isOvernight)

        let validOnce = Schedule(
            id: "writing-2027-01-15",
            enabled: true,
            from: "2027-01-15T09:00:00+01:00",
            until: "2027-01-15T11:30:00+01:00"
        )
        XCTAssertTrue(LockinValidator.validateSchedule(validOnce).isEmpty)

        let badID = Schedule(id: "-invalid", days: ["mon"], start: "09:00", end: "10:00")
        XCTAssertFalse(LockinValidator.validateSchedule(badID).isEmpty)
    }

    // MARK: - Unix Domain Socket IPC Test

    func testDaemonClientUnixSocketRoundTrip() throws {
        let socketURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lockin-test-\(UUID().uuidString.prefix(8)).sock")
        let path = socketURL.path
        unlink(path)
        defer { unlink(path) }

        let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        defer { close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = UInt8(bitPattern: b) }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(Darwin.listen(serverFD, 2), 0)

        let serverExpectation = expectation(description: "Mock daemon handled request")
        DispatchQueue.global().async {
            let clientFD = Darwin.accept(serverFD, nil, nil)
            if clientFD >= 0 {
                var buf = [UInt8](repeating: 0, count: 4096)
                _ = Darwin.read(clientFD, &buf, buf.count)
                let reply = """
                {"state":{"config":{"mode":"blocklist","hosts":["example.com"]},"sessions":[]},"now":"2026-12-15T21:00:00Z","alerts_enabled":false,"alerts_clear":true}
                """
                reply.utf8CString.withUnsafeBytes { raw in
                    _ = Darwin.write(clientFD, raw.baseAddress!, raw.count - 1)
                }
                close(clientFD)
            }
            serverExpectation.fulfill()
        }

        let client = DaemonClient(socketPath: path, timeoutSeconds: 5)
        let response = try client.status()
        wait(for: [serverExpectation], timeout: 3.0)
        XCTAssertEqual(response.state.config.mode, "blocklist")
        XCTAssertEqual(response.state.config.hosts, ["example.com"])
        XCTAssertTrue(response.state.sessions.isEmpty)
    }

    // MARK: - Atomic Config File Persistence

    func testAtomicConfigSaveAndLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lockin-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")

        let cfg = LockinConfig(
            mode: "blocklist",
            hosts: ["reddit.com", "youtube.com"],
            domainPF: DomainPFConfig(enabled: true, exclude: ["youtube.com"]),
            timezone: "Europe/Berlin",
            schedules: [
                Schedule(id: "workdays", enabled: true, days: ["mon", "tue"], start: "09:00", end: "17:00")
            ],
            alerts: AlertConfig(enabled: true, interval: "10m", message: "Stay focused", sessionDuration: "1h")
        )

        try ConfigFileStore.save(cfg, to: file)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        let loaded = try ConfigFileStore.load(from: file)
        XCTAssertEqual(loaded, cfg)
    }

    func testGeneratedConfigPassesRealLockinCheckCLI() throws {
        // Verify all config variants generated by the GUI pass Go's strict `lockin check`
        // (unknown fields disallowed, schedules, domain_pf, allowlist, alerts).
        let candidates = [
            "/usr/local/bin/lockin",
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("build/lockin").path
        ]
        guard let cliPath = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("No compiled lockin CLI binary found for integration check.")
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lockin-cli-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let client = DaemonClient(cliPath: cliPath)

        let blocklistCfg = LockinConfig(
            mode: "blocklist",
            hosts: ["youtube.com", "203.0.113.0/24", "2001:db8::/32"],
            domainPF: DomainPFConfig(enabled: true, exclude: ["youtube.com"]),
            timezone: "Europe/Berlin",
            schedules: [
                Schedule(id: "weekday-work", enabled: true, days: ["mon", "tue", "wed", "thu", "fri"], start: "09:00", end: "17:00"),
                Schedule(id: "overnight-rest", enabled: false, days: ["sun"], start: "22:30", end: "07:00"),
                Schedule(id: "deep-work-once", enabled: true, from: "2027-01-15T09:00:00+01:00", until: "2027-01-15T11:30:00+01:00")
            ],
            alerts: AlertConfig(enabled: true, interval: "10m", message: "Stay focused!", sessionDuration: "1h")
        )
        let blockFile = dir.appendingPathComponent("blocklist.json")
        try ConfigFileStore.save(blocklistCfg, to: blockFile)
        XCTAssertNoThrow(try client.checkConfigFile(at: blockFile))

        let allowlistCfg = LockinConfig(
            mode: "allowlist",
            hosts: ["example.com"],
            domainPF: DomainPFConfig(enabled: true, exclude: ["example.com"]), // must be stripped on encode
            timezone: "UTC",
            schedules: [],
            alerts: AlertConfig(enabled: false)
        )
        let allowFile = dir.appendingPathComponent("allowlist.json")
        try ConfigFileStore.save(allowlistCfg, to: allowFile)
        XCTAssertNoThrow(try client.checkConfigFile(at: allowFile))
    }

    func testNormalizedConfigComparisonMatchesDaemonShape() {
        let diskCfg = LockinConfig(
            mode: "blocklist",
            hosts: ["YouTube.com.", "reddit.com", "youtube.com"],
            domainPF: DomainPFConfig(enabled: false, exclude: []),
            timezone: "Local",
            schedules: [],
            alerts: AlertConfig(enabled: false, interval: "10m", message: AlertConfig.defaultMessage, sessionDuration: "1h")
        )
        let daemonCfg = LockinConfig(
            mode: "blocklist",
            hosts: ["youtube.com", "reddit.com"],
            domainPF: nil,
            timezone: nil,
            schedules: nil,
            alerts: nil
        )
        XCTAssertEqual(diskCfg.normalizedForComparison(), daemonCfg.normalizedForComparison())
    }
}
