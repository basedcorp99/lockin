import Foundation
import Combine
import SwiftUI
import AppKit
import LockinCore

public enum SidebarTab: String, CaseIterable, Identifiable {
    case session = "Session"
    case policy = "Hosts & Policy"
    case schedules = "Schedules"
    case alerts = "Alerts"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .session: return "lock.shield"
        case .policy: return "network.badge.shield.half.filled"
        case .schedules: return "calendar.badge.clock"
        case .alerts: return "bell.badge"
        }
    }
}

public struct StatusBanner: Equatable, Identifiable {
    public enum Kind: Equatable {
        case success
        case warning
        case error
        case info
    }
    public let id = UUID()
    public let kind: Kind
    public let message: String
}

@MainActor
public final class LockinViewModel: ObservableObject {
    // MARK: - Daemon State
    @Published public var daemonConnected: Bool = false
    @Published public var daemonError: String?
    @Published public var enforcementError: String?
    @Published public var daemonState: LockinState?
    @Published public var alertStatus: AlertStatus?
    @Published public var nativePermission: String?
    @Published public var currentTime: Date = Date()
    @Published public var lastRefresh: Date?
    @Published public var isBusy: Bool = false

    // MARK: - Navigation & Feedback
    @Published public var selectedTab: SidebarTab = .session
    @Published public var banner: StatusBanner?

    // MARK: - Session Input
    @Published public var durationInput: String = "1h"

    // MARK: - Config Editor State
    @Published public var configURL: URL
    @Published public var configFileMissing: Bool = false
    @Published public var configLoadError: String?
    @Published public var draftConfig: LockinConfig = ConfigFileStore.defaultConfig()
    @Published public var savedDiskConfig: LockinConfig?

    // MARK: - Autosave State
    @Published public private(set) var isSavingConfig: Bool = false
    @Published public private(set) var autosaveError: String?

    private var autosaveCancellable: AnyCancellable?
    private var autosaveQueued: Bool = false
    private static let autosaveDelay: TimeInterval = 0.8

    private let client = DaemonClient()
    private var clockOffset: TimeInterval = 0
    private var tickTimer: Timer?
    private var pollCounter: Int = 0
    private var isPolling: Bool = false
    private var hasSeededDraftFromDaemon: Bool = false
    private var bannerDismissTask: Task<Void, Never>?

    private static let configPathDefaultsKey = "lockin.gui.configPath"

    public init() {
        if let stored = UserDefaults.standard.string(forKey: Self.configPathDefaultsKey), !stored.isEmpty {
            self.configURL = URL(fileURLWithPath: stored)
        } else {
            self.configURL = LockinPaths.defaultConfigURL
        }
        loadConfigFromDisk(silent: true)
        startTimers()
        startAutosave()
        Task {
            await refreshStatus(includeNativePermission: true)
        }
    }

    deinit {
        tickTimer?.invalidate()
    }

    // MARK: - Derived State

    public var activeSessions: [Session] {
        guard let sessions = daemonState?.sessions else { return [] }
        return sessions
            .filter { $0.end > currentTime }
            .sorted { $0.end < $1.end }
    }

    public var manualSession: Session? {
        activeSessions.first { $0.kind == "manual" }
    }

    public var scheduledSessions: [Session] {
        activeSessions.filter { $0.kind == "schedule" }
    }

    public var isLockedIn: Bool {
        !activeSessions.isEmpty
    }

    public var isOnEmergencyBreak: Bool {
        !activeSessions.isEmpty && activeSessions.allSatisfy { $0.isOnBreak(at: currentTime) }
    }

    public var anySessionOnBreak: Bool {
        activeSessions.contains { $0.isOnBreak(at: currentTime) }
    }

    /// The primary session to feature in the hero timer / menu bar (furthest ending session).
    public var primarySession: Session? {
        activeSessions.max { $0.end < $1.end }
    }

    /// Remaining seconds until all active sessions finish.
    public var overallRemainingSeconds: TimeInterval {
        guard let latest = primarySession else { return 0 }
        return max(0, latest.end.timeIntervalSince(currentTime))
    }

    /// Remaining seconds in the current emergency break (shortest active break deadline).
    public var activeBreakRemainingSeconds: TimeInterval? {
        let breakEnds = activeSessions.compactMap { session -> Date? in
            guard let b = session.breakUntil, currentTime < b else { return nil }
            return b
        }
        guard let soonest = breakEnds.min() else { return nil }
        return max(0, soonest.timeIntervalSince(currentTime))
    }

    public var canTakeEmergencyBreak: Bool {
        !activeSessions.isEmpty && activeSessions.allSatisfy { !$0.breakUsed && !$0.isOnBreak(at: currentTime) }
    }

    public var breakUnavailableReason: String? {
        if activeSessions.isEmpty {
            return "No active session."
        }
        if anySessionOnBreak {
            return "Emergency break is already active."
        }
        if activeSessions.contains(where: { $0.breakUsed }) {
            return "Every active session must have an unused emergency break."
        }
        return nil
    }

    public var effectiveNotificationPermission: String {
        if let native = nativePermission, !native.isEmpty, native != "unknown" {
            return native
        }
        if let daemonPerm = alertStatus?.permission, !daemonPerm.isEmpty {
            return daemonPerm
        }
        return "unknown"
    }

    public var isConfigDirty: Bool {
        guard let saved = savedDiskConfig else {
            guard let daemonCfg = daemonState?.config else { return false }
            return draftConfig.normalizedForComparison() != daemonCfg.normalizedForComparison()
        }
        return draftConfig != saved
    }

    public var differsFromDaemonConfig: Bool {
        guard let daemonCfg = daemonState?.config else { return false }
        return draftConfig.normalizedForComparison() != daemonCfg.normalizedForComparison()
    }

    public var draftValidationIssues: [String] {
        LockinValidator.validateConfig(draftConfig)
    }

    public var parsedDurationPreview: Result<TimeInterval, Error> {
        do {
            let secs = try GoDuration.parseTimeInterval(durationInput)
            return .success(secs)
        } catch {
            return .failure(error)
        }
    }

    public var menuBarTitle: String {
        if !daemonConnected {
            return ""
        }
        if let breakRemaining = activeBreakRemainingSeconds {
            return GoDuration.formatMenuBar(breakRemaining)
        }
        if isLockedIn {
            return GoDuration.formatMenuBar(overallRemainingSeconds)
        }
        return ""
    }

    public var menuBarIcon: String {
        if !daemonConnected || (enforcementError != nil && !enforcementError!.isEmpty) {
            return "exclamationmark.triangle.fill"
        }
        if activeBreakRemainingSeconds != nil {
            return "pause.circle.fill"
        }
        if isLockedIn {
            return "lock.fill"
        }
        return "lock.open"
    }

    // MARK: - Polling & Timers

    private func startTimers() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentTime = Date().addingTimeInterval(self.clockOffset)
                self.pollCounter += 1
                // Poll daemon every 2 seconds (or every 15s for native permission)
                if self.pollCounter % 2 == 0 {
                    let checkNative = (self.pollCounter % 16 == 0) || (self.selectedTab == .alerts && self.pollCounter % 6 == 0)
                    await self.refreshStatus(includeNativePermission: checkNative)
                }
            }
        }
    }

    public func refreshStatus(includeNativePermission: Bool = false) async {
        guard !isPolling else { return }
        isPolling = true
        defer { isPolling = false }

        let client = self.client
        let result: (Result<DaemonResponse, Error>, String?) = await Task.detached(priority: .utility) {
            let daemonRes = Result { try client.status() }
            let perm = includeNativePermission ? client.queryNativeNotificationPermission() : nil
            return (daemonRes, perm)
        }.value

        if let perm = result.1 {
            self.nativePermission = perm
        }

        switch result.0 {
        case .success(let response):
            applyDaemonResponse(response)
        case .failure(let error):
            self.daemonConnected = false
            self.daemonError = error.localizedDescription
        }
    }

    private func applyDaemonResponse(_ response: DaemonResponse) {
        let wasDisconnected = !self.daemonConnected
        self.daemonConnected = true
        self.daemonError = nil
        self.enforcementError = response.enforcementError?.isEmpty == false ? response.enforcementError : nil
        self.daemonState = response.state
        self.alertStatus = response.alerts
        self.clockOffset = response.now.timeIntervalSinceNow
        self.currentTime = Date().addingTimeInterval(self.clockOffset)
        self.lastRefresh = Date()

        // If config file wasn't on disk yet, seed draft once from daemon config without overwriting user edits.
        if configFileMissing && savedDiskConfig == nil && !hasSeededDraftFromDaemon {
            self.draftConfig = response.state.config
            self.hasSeededDraftFromDaemon = true
        }

        // Edits made while the daemon was unreachable are saved once it comes back.
        if wasDisconnected && isConfigDirty && autosaveError == nil {
            Task { await autosaveIfNeeded() }
        }
    }

    // MARK: - Session Actions

    public func startManualSession(durationText: String? = nil) async {
        let raw = durationText ?? durationInput
        let ns: Int64
        do {
            ns = try GoDuration.parseNanoseconds(raw)
        } catch {
            showBanner(.error, error.localizedDescription)
            return
        }

        isBusy = true
        defer { isBusy = false }

        let client = self.client
        let res = await Task.detached(priority: .userInitiated) {
            Result { try client.start(durationNanoseconds: ns) }
        }.value

        switch res {
        case .success(let response):
            applyDaemonResponse(response)
            let secs = Double(ns) / 1_000_000_000.0
            if let enf = response.enforcementError, !enf.isEmpty {
                showBanner(.warning, "Session started, but enforcement reported an error: \(enf)")
            } else {
                showBanner(.success, "Locked in for \(GoDuration.formatShort(secs)).")
            }
        case .failure(let error):
            showBanner(.error, error.localizedDescription)
        }
    }

    public func takeEmergencyBreak() async {
        isBusy = true
        defer { isBusy = false }

        let client = self.client
        let res = await Task.detached(priority: .userInitiated) {
            Result { try client.takeBreak() }
        }.value

        switch res {
        case .success(let response):
            applyDaemonResponse(response)
            showBanner(.warning, "Emergency break started (up to 3 minutes). Session timers continue.")
        case .failure(let error):
            showBanner(.error, error.localizedDescription)
        }
    }

    // MARK: - Config Persistence & Reload

    public func setConfigURL(_ url: URL) {
        self.configURL = url
        self.hasSeededDraftFromDaemon = false
        UserDefaults.standard.set(url.path, forKey: Self.configPathDefaultsKey)
        loadConfigFromDisk(silent: false)
    }

    public func resetToDefaultConfigURL() {
        UserDefaults.standard.removeObject(forKey: Self.configPathDefaultsKey)
        self.configURL = LockinPaths.defaultConfigURL
        self.hasSeededDraftFromDaemon = false
        loadConfigFromDisk(silent: false)
    }

    public func loadConfigFromDisk(silent: Bool = false) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: configURL.path) {
            self.configFileMissing = true
            self.configLoadError = nil
            self.savedDiskConfig = nil
            if let daemonCfg = daemonState?.config {
                self.draftConfig = daemonCfg
            }
            if !silent {
                showBanner(.info, "Config file not found at \(configURL.path).")
            }
            return
        }

        do {
            let loaded = try ConfigFileStore.load(from: configURL)
            self.configFileMissing = false
            self.configLoadError = nil
            self.savedDiskConfig = loaded
            self.draftConfig = loaded
            if !silent {
                showBanner(.info, "Loaded configuration from disk.")
            }
        } catch {
            self.configFileMissing = false
            self.configLoadError = error.localizedDescription
            if !silent {
                showBanner(.error, "Failed to read config: \(error.localizedDescription)")
            }
        }
    }

    public func createDefaultConfigFile() {
        if FileManager.default.fileExists(atPath: configURL.path) {
            showBanner(.warning, "Config file already exists at \(configURL.path).")
            loadConfigFromDisk(silent: true)
            return
        }
        let cfg = daemonState?.config ?? ConfigFileStore.defaultConfig()
        do {
            try ConfigFileStore.save(cfg, to: configURL)
            self.configFileMissing = false
            self.configLoadError = nil
            self.savedDiskConfig = cfg
            self.draftConfig = cfg
            showBanner(.success, "Created \(configURL.path).")
        } catch {
            showBanner(.error, "Failed to create config: \(error.localizedDescription)")
        }
    }

    public func discardDraftChanges() {
        if let saved = savedDiskConfig {
            self.draftConfig = saved
            self.autosaveError = nil
            showBanner(.info, "Reverted unsaved edits.")
        } else if let daemonCfg = daemonState?.config {
            self.draftConfig = daemonCfg
            showBanner(.info, "Reset draft to daemon's accepted configuration.")
        }
    }

    /// Debounces edits to `draftConfig`, then validates, writes, and reloads automatically.
    private func startAutosave() {
        autosaveCancellable = $draftConfig
            .removeDuplicates()
            .dropFirst()
            .debounce(for: .seconds(Self.autosaveDelay), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.autosaveIfNeeded()
                }
            }
    }

    /// True while an edit is waiting for the debounce or being written.
    public var hasPendingAutosave: Bool {
        isSavingConfig || (isConfigDirty && draftValidationIssues.isEmpty && autosaveError == nil && daemonConnected)
    }

    public func autosaveIfNeeded() async {
        guard isConfigDirty else {
            autosaveError = nil
            return
        }
        // Incomplete edits (e.g. a half-typed timezone) are shown inline and saved once valid.
        guard draftValidationIssues.isEmpty, daemonConnected, configLoadError == nil else { return }
        if isSavingConfig {
            autosaveQueued = true
            return
        }
        await saveAndReloadConfig()
        if autosaveQueued {
            autosaveQueued = false
            await autosaveIfNeeded()
        }
    }

    public func saveAndReloadConfig() async {
        let original = draftConfig
        let cfg = sanitizedConfig(original)
        let issues = LockinValidator.validateConfig(cfg)
        if let first = issues.first {
            autosaveError = first
            return
        }

        isSavingConfig = true
        defer { isSavingConfig = false }

        let url = self.configURL
        let client = self.client

        let result: Result<(LockinConfig, DaemonResponse), Error> = await Task.detached(priority: .userInitiated) {
            Result {
                // 1. Verify against CLI validator before overwriting the user's file.
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("lockin-validate-\(UUID().uuidString).json")
                defer { try? FileManager.default.removeItem(at: tmp) }
                try ConfigFileStore.save(cfg, to: tmp)
                try client.checkConfigFile(at: tmp)

                // 2. Atomically persist with 0600 permissions.
                try ConfigFileStore.save(cfg, to: url)

                // 3. Reload into the running daemon.
                let response = try client.reload(config: cfg)
                return (cfg, response)
            }
        }.value

        switch result {
        case .success(let (savedCfg, response)):
            self.configFileMissing = false
            self.configLoadError = nil
            self.autosaveError = nil
            self.savedDiskConfig = savedCfg
            // Only adopt the normalized copy if the user hasn't kept editing meanwhile.
            if self.draftConfig == original {
                self.draftConfig = savedCfg
            } else {
                autosaveQueued = true
            }
            applyDaemonResponse(response)
            if let enf = response.enforcementError, !enf.isEmpty {
                showBanner(.warning, "Saved, but enforcement reported: \(enf)")
            }
        case .failure(let error):
            self.autosaveError = error.localizedDescription
            showBanner(.error, "Couldn't save config: \(error.localizedDescription)")
        }
    }

    /// Reloads whatever is currently on disk at `configURL` into the daemon (useful from Menu Bar).
    public func reloadDiskConfigToDaemon() async {
        isBusy = true
        defer { isBusy = false }

        let url = self.configURL
        let client = self.client

        let result: Result<(LockinConfig, DaemonResponse), Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try client.checkConfigFile(at: url)
                let loaded = try ConfigFileStore.load(from: url)
                let response = try client.reload(config: loaded)
                return (loaded, response)
            }
        }.value

        switch result {
        case .success(let (loaded, response)):
            self.configFileMissing = false
            self.configLoadError = nil
            self.savedDiskConfig = loaded
            self.draftConfig = loaded
            applyDaemonResponse(response)
            showBanner(.success, "Reloaded \(url.lastPathComponent) into daemon.")
        case .failure(let error):
            showBanner(.error, error.localizedDescription)
        }
    }

    public func draftJSONString() -> String {
        let cfg = sanitizedConfig(draftConfig)
        guard let data = try? ConfigFileStore.encodePretty(cfg),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    public func applyRawJSON(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8) else {
            return "Invalid UTF-8 text."
        }
        do {
            let decoded = try LockinJSON.makeDecoder().decode(LockinConfig.self, from: data)
            let issues = LockinValidator.validateConfig(decoded)
            if let first = issues.first {
                return first
            }
            self.draftConfig = decoded
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Alerts Actions

    public func authorizeAlerts() async {
        isBusy = true
        defer { isBusy = false }

        let client = self.client
        let res = await Task.detached(priority: .userInitiated) {
            Result { try client.authorizeAlerts() }
        }.value

        switch res {
        case .success:
            showBanner(.info, "Requested notification permission. Approve the macOS prompt or enable Lockin Alerts in System Settings.")
            // Refresh native permission shortly after prompt opens
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await refreshStatus(includeNativePermission: true)
        case .failure(let error):
            showBanner(.error, error.localizedDescription)
        }
    }

    public func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public func revealConfigInFinder() {
        if FileManager.default.fileExists(atPath: configURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([configURL])
        } else {
            NSWorkspace.shared.open(configURL.deletingLastPathComponent())
        }
    }

    public func chooseConfigFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = configURL.deletingLastPathComponent()
        panel.message = "Choose a lockin JSON configuration file"
        if panel.runModal() == .OK, let url = panel.url {
            setConfigURL(url)
        }
    }

    // MARK: - Helpers

    private func sanitizedConfig(_ cfg: LockinConfig) -> LockinConfig {
        var copy = cfg
        copy.hosts = LockinValidator.normalizedUniqueHosts(cfg.hosts)
        if copy.mode == "allowlist" {
            copy.domainPF = nil
        } else if var pf = copy.domainPF {
            let cleaned = LockinValidator.normalizedUniqueHosts(pf.excludeList)
            pf.exclude = cleaned.isEmpty ? nil : cleaned
            copy.domainPF = pf
        }
        if let tz = copy.timezone?.trimmingCharacters(in: .whitespacesAndNewlines), !tz.isEmpty {
            copy.timezone = tz
        } else {
            copy.timezone = "Local"
        }
        return copy
    }

    public func showBanner(_ kind: StatusBanner.Kind, _ message: String) {
        bannerDismissTask?.cancel()
        let item = StatusBanner(kind: kind, message: message)
        self.banner = item
        if kind == .success || kind == .info {
            bannerDismissTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled, self?.banner?.id == item.id {
                    self?.banner = nil
                }
            }
        }
    }

    public func dismissBanner() {
        bannerDismissTask?.cancel()
        banner = nil
    }
}
