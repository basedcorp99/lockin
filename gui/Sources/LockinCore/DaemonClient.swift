import Foundation
import Darwin

public enum LockinPaths {
    public static let socketPath = "/var/run/lockin/control.sock"
    public static let cliBinaryPath = "/usr/local/bin/lockin"
    public static let notificationBundlePath = "/Library/Application Support/lockin/Lockin Alerts.app"
    public static let notificationExecutablePath = "/Library/Application Support/lockin/Lockin Alerts.app/Contents/MacOS/lockin-notify"
    public static let notificationBundleID = "local.lockin.notifications"

    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lockin/config.json")
    }
}

public enum DaemonClientError: LocalizedError, Equatable {
    case socketPathTooLong
    case daemonUnavailable(String)
    case socketIO(String)
    case daemonError(String)
    case invalidResponse(String)
    case cliError(String)

    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong:
            return "Control socket path exceeds Unix domain socket limit."
        case .daemonUnavailable(let detail):
            return "Daemon unavailable (\(detail)). Run ./install.sh to install and start the root daemon."
        case .socketIO(let detail):
            return "Socket communication error: \(detail)"
        case .daemonError(let message):
            return message
        case .invalidResponse(let detail):
            return "Invalid daemon response: \(detail)"
        case .cliError(let detail):
            return detail
        }
    }
}

public struct DaemonClient: Sendable {
    public let socketPath: String
    public let cliPath: String
    public let timeoutSeconds: Int

    public init(
        socketPath: String = LockinPaths.socketPath,
        cliPath: String = LockinPaths.cliBinaryPath,
        timeoutSeconds: Int = 15
    ) {
        self.socketPath = socketPath
        self.cliPath = cliPath
        self.timeoutSeconds = timeoutSeconds
    }

    /// Sends a single JSON request over the Unix domain socket and reads the JSON response.
    /// Matches Go's `call(req request)` in `main.go`.
    public func send(_ request: DaemonRequest) throws -> DaemonResponse {
        let payload = try LockinJSON.makeEncoder(pretty: false).encode(request) + Data([0x0A])

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw DaemonClientError.socketIO(String(cString: strerror(errno)))
        }
        defer { close(fd) }

        // Prevent SIGPIPE on broken socket
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            throw DaemonClientError.socketPathTooLong
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, byte) in pathBytes.enumerated() {
                buf[i] = UInt8(bitPattern: byte)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        if connectResult != 0 {
            let msg = String(cString: strerror(errno))
            throw DaemonClientError.daemonUnavailable(msg)
        }

        // Write entire payload
        try payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: totalSent), rawBuf.count - totalSent)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw DaemonClientError.socketIO(String(cString: strerror(errno)))
                }
                if n == 0 {
                    throw DaemonClientError.socketIO("connection closed during write")
                }
                totalSent += n
            }
        }

        // Read until EOF (daemon closes connection right after encoding JSON)
        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw DaemonClientError.socketIO(String(cString: strerror(errno)))
            }
            if n == 0 { break }
            responseData.append(chunk, count: n)
            if responseData.count > 4 * 1024 * 1024 {
                throw DaemonClientError.invalidResponse("response exceeded 4 MiB")
            }
        }

        guard !responseData.isEmpty else {
            throw DaemonClientError.invalidResponse("empty response from daemon")
        }

        let decoded: DaemonResponse
        do {
            decoded = try LockinJSON.makeDecoder().decode(DaemonResponse.self, from: responseData)
        } catch {
            throw DaemonClientError.invalidResponse(error.localizedDescription)
        }

        if let err = decoded.error, !err.isEmpty {
            throw DaemonClientError.daemonError(err)
        }
        return decoded
    }

    public func status() throws -> DaemonResponse {
        try send(DaemonRequest(command: "status"))
    }

    public func start(durationNanoseconds: Int64) throws -> DaemonResponse {
        try send(DaemonRequest(command: "start", duration: durationNanoseconds))
    }

    public func takeBreak() throws -> DaemonResponse {
        try send(DaemonRequest(command: "break"))
    }

    public func reload(config: LockinConfig) throws -> DaemonResponse {
        try send(DaemonRequest(command: "reload", config: config))
    }

    // MARK: - CLI & Native Helper Bridges

    /// Runs `lockin check --config <path>` when the CLI binary is available,
    /// returning Go's exact parse/validation result.
    public func checkConfigFile(at url: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: cliPath) else {
            // Fall back to local Swift validation if CLI binary isn't installed at /usr/local/bin/lockin.
            let data = try Data(contentsOf: url)
            let cfg = try LockinJSON.makeDecoder().decode(LockinConfig.self, from: data)
            let issues = LockinValidator.validateConfig(cfg)
            if let first = issues.first {
                throw DaemonClientError.cliError(first)
            }
            return
        }
        let result = try runProcess(executable: cliPath, arguments: ["check", "--config", url.path])
        if result.exitCode != 0 {
            let msg = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "Configuration check failed (exit \(result.exitCode))."
            throw DaemonClientError.cliError(msg.replacingOccurrences(of: "lockin: ", with: ""))
        }
    }

    /// Reads the live macOS notification permission from the installed Lockin Alerts helper.
    public func queryNativeNotificationPermission() -> String? {
        let helper = LockinPaths.notificationExecutablePath
        guard FileManager.default.isExecutableFile(atPath: helper) else { return nil }
        guard let result = try? runProcess(executable: helper, arguments: ["--status"]),
              result.exitCode == 0,
              let data = result.stdout.data(using: .utf8),
              let status = try? JSONDecoder().decode(NativeNotificationStatus.self, from: data) else {
            return nil
        }
        return status.permission
    }

    /// Explicitly requests macOS notification permission as the logged-in user.
    public func authorizeAlerts() throws {
        if FileManager.default.isExecutableFile(atPath: cliPath) {
            let result = try runProcess(executable: cliPath, arguments: ["alerts", "authorize"])
            if result.exitCode != 0 {
                let msg = [result.stderr, result.stdout]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? "Failed to request notification authorization."
                throw DaemonClientError.cliError(msg.replacingOccurrences(of: "lockin: ", with: ""))
            }
            return
        }
        // Fallback: register bundle and open lockin-alerts://authorize directly
        guard FileManager.default.isExecutableFile(atPath: LockinPaths.notificationExecutablePath) else {
            throw DaemonClientError.cliError("Lockin Alerts helper is not installed. Run ./install.sh first.")
        }
        let lsreg = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        _ = try runProcess(executable: lsreg, arguments: ["-f", LockinPaths.notificationBundlePath])
        let res = try runProcess(
            executable: "/usr/bin/open",
            arguments: ["-g", "-b", LockinPaths.notificationBundleID, "lockin-alerts://authorize"]
        )
        if res.exitCode != 0 {
            throw DaemonClientError.cliError(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private struct ProcessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func runProcess(executable: String, arguments: [String]) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            throw DaemonClientError.cliError("Failed to launch \(executable): \(error.localizedDescription)")
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }
}

// MARK: - Atomic Config File Persistence

public enum ConfigFileStore {
    public static func load(from url: URL) throws -> LockinConfig {
        let data = try Data(contentsOf: url)
        return try LockinJSON.makeDecoder().decode(LockinConfig.self, from: data)
    }

    public static func loadRawJSON(from url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard let str = String(data: data, encoding: .utf8) else {
            throw ValidationError.message("Configuration file is not valid UTF-8.")
        }
        return str
    }

    public static func encodePretty(_ config: LockinConfig) throws -> Data {
        var data = try LockinJSON.makeEncoder(pretty: true).encode(config)
        data.append(0x0A)
        return data
    }

    /// Atomically writes the config file with `0600` permissions (matching Go's `init` / `atomicWrite`).
    public static func save(_ config: LockinConfig, to url: URL) throws {
        let data = try encodePretty(config)
        try saveRawData(data, to: url)
    }

    public static func saveRawData(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let tempURL = dir.appendingPathComponent(".lockin-gui-\(UUID().uuidString).tmp")
        FileManager.default.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    public static func defaultConfig() -> LockinConfig {
        LockinConfig(
            mode: "blocklist",
            hosts: ["example.com"],
            domainPF: DomainPFConfig(enabled: false, exclude: []),
            timezone: "Local",
            schedules: [],
            alerts: AlertConfig(
                enabled: false,
                interval: AlertConfig.defaultInterval,
                message: AlertConfig.defaultMessage,
                sessionDuration: AlertConfig.defaultSessionDuration
            )
        )
    }
}
