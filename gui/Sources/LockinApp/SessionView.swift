import SwiftUI
import LockinCore

struct SessionView: View {
    @EnvironmentObject private var vm: LockinViewModel
    @State private var showBreakConfirm = false
    @State private var expandedSessionIDs: Set<String> = []

    private let durationPresets = ["15m", "30m", "45m", "1h", "1h30m", "2h", "4h"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !vm.daemonConnected {
                    daemonOfflineCard
                } else {
                    if let enforcementError = vm.enforcementError {
                        enforcementWarningCard(enforcementError)
                    }
                    heroCard
                    if vm.manualSession == nil {
                        startManualSessionCard
                    }
                    if !vm.activeSessions.isEmpty {
                        activeSessionsSection
                    }
                    acceptedConfigSummaryCard
                }
            }
            .padding(20)
        }
        .navigationTitle("Session")
        .confirmationDialog(
            "Take 3-Minute Emergency Break?",
            isPresented: $showBreakConfirm,
            titleVisibility: .visible
        ) {
            Button("Start 3-Minute Break", role: .destructive) {
                Task { await vm.takeEmergencyBreak() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This consumes the single emergency break of every active session. Blocking pauses for up to 3 minutes while session timers continue running.")
        }
    }

    // MARK: - Daemon Offline

    private var daemonOfflineCard: some View {
        CardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lockin Daemon Unavailable")
                            .font(.headline)
                        Text(vm.daemonError ?? "Could not connect to /var/run/lockin/control.sock.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Install and start the root launchd daemon once from the repository directory:")
                    .font(.callout)
                Text("./install.sh")
                    .font(.callout.monospaced())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                    .textSelection(.enabled)

                HStack {
                    Button("Retry Connection") {
                        Task { await vm.refreshStatus(includeNativePermission: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func enforcementWarningCard(_ message: String) -> some View {
        CardContainer {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Enforcement Unhealthy")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
        }
    }

    // MARK: - Hero Status Card

    private var heroCard: some View {
        CardContainer {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: heroIcon)
                                .font(.title2)
                                .foregroundStyle(heroColor)
                            Text(heroTitle)
                                .font(.title2.weight(.semibold))
                            StatusPill(text: heroBadgeText, color: heroColor)
                        }
                        Text(heroSubtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if vm.isLockedIn {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(GoDuration.formatCountdown(
                                vm.activeBreakRemainingSeconds ?? vm.overallRemainingSeconds
                            ))
                            .font(.system(size: 38, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(vm.activeBreakRemainingSeconds != nil ? .orange : .primary)

                            if let breakLeft = vm.activeBreakRemainingSeconds {
                                Text("break ends \(Formatters.deadlineString(vm.currentTime.addingTimeInterval(breakLeft), relativeTo: vm.currentTime))")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            } else if let primary = vm.primarySession {
                                Text("ends \(Formatters.deadlineString(primary.end, relativeTo: vm.currentTime))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if let primary = vm.primarySession {
                    let total = max(1, primary.end.timeIntervalSince(primary.start))
                    let elapsed = max(0, min(total, vm.currentTime.timeIntervalSince(primary.start)))
                    ProgressView(value: elapsed, total: total)
                        .tint(vm.anySessionOnBreak ? .orange : .accentColor)
                }

                if vm.isLockedIn {
                    Divider()
                    HStack {
                        if let reason = vm.breakUnavailableReason {
                            Label(reason, systemImage: "pause.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Label("One 3-minute emergency break available for active session(s).", systemImage: "pause.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            showBreakConfirm = true
                        } label: {
                            Label("Emergency Break (3m)", systemImage: "pause.fill")
                        }
                        .disabled(!vm.canTakeEmergencyBreak || vm.isBusy)
                    }
                }
            }
        }
    }

    private var heroIcon: String {
        if vm.anySessionOnBreak { return "pause.circle.fill" }
        if vm.isLockedIn { return "lock.fill" }
        return "lock.open.fill"
    }

    private var heroColor: Color {
        if vm.anySessionOnBreak { return .orange }
        if vm.isLockedIn { return .green }
        return .secondary
    }

    private var heroTitle: String {
        if vm.anySessionOnBreak { return "Emergency Break Active" }
        if vm.isLockedIn { return "Locked In" }
        return "Unlocked"
    }

    private var heroBadgeText: String {
        if vm.anySessionOnBreak { return "Paused" }
        if vm.isLockedIn {
            let count = vm.activeSessions.count
            return count == 1 ? "1 Active Session" : "\(count) Active Sessions"
        }
        return "Idle"
    }

    private var heroSubtitle: String {
        if vm.anySessionOnBreak {
            return "Restrictions are temporarily suspended for sessions on break. Session deadlines continue counting down."
        }
        if vm.isLockedIn {
            let modes = Set(vm.activeSessions.map(\.policy.mode)).sorted().joined(separator: " + ")
            return "Enforcing \(modes) restrictions. Sessions cannot be stopped, shortened, or reset."
        }
        return "No active focus session. Start a manual lock-in below or configure automatic schedules."
    }

    // MARK: - Start Manual Session Card

    private var startManualSessionCard: some View {
        CardContainer {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Start Manual Lock-in")
                        .font(.headline)
                    Spacer()
                    if case .success(let secs) = vm.parsedDurationPreview {
                        let end = vm.currentTime.addingTimeInterval(secs)
                        Text("Ends at \(Formatters.deadlineString(end, relativeTo: vm.currentTime))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                // Preset chips
                HStack(spacing: 8) {
                    ForEach(durationPresets, id: \.self) { preset in
                        let selected = vm.durationInput.trimmingCharacters(in: .whitespaces) == preset
                        SelectableChipButton(title: preset, isSelected: selected) {
                            vm.durationInput = preset
                        }
                    }
                }

                HStack(spacing: 10) {
                    TextField("Duration (e.g. 90m, 1h30m, 45s)", text: $vm.durationInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .onSubmit {
                            Task { await vm.startManualSession() }
                        }

                    Button {
                        Task { await vm.startManualSession() }
                    } label: {
                        Label("Lock In", systemImage: "lock.fill")
                            .frame(minWidth: 96)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isBusy || (try? GoDuration.parseNanoseconds(vm.durationInput)) == nil)
                }

                if case .failure(let err) = vm.parsedDurationPreview, !vm.durationInput.isEmpty {
                    Text(err.localizedDescription)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else {
                    Text("Uses the daemon's accepted configuration. There is deliberately no stop, shorten, or reset command.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Active Sessions

    private var activeSessionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Active Sessions")
                .font(.headline)

            ForEach(vm.activeSessions) { session in
                CardContainer {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(session.displayName)
                                        .font(.headline)
                                    StatusPill(
                                        text: session.policy.mode.capitalized,
                                        color: session.policy.mode == "allowlist" ? .purple : .blue
                                    )
                                    if session.isOnBreak(at: vm.currentTime) {
                                        StatusPill(text: "On Break", color: .orange)
                                    } else if session.breakUsed {
                                        StatusPill(text: "Break Used", color: .secondary)
                                    } else {
                                        StatusPill(text: "Break Unused", color: .green)
                                    }
                                }

                                Text("Started \(Formatters.deadlineString(session.start, relativeTo: vm.currentTime)) • Ends \(Formatters.deadlineString(session.end, relativeTo: vm.currentTime))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Text(GoDuration.formatCountdown(max(0, session.end.timeIntervalSince(vm.currentTime))))
                                .font(.title3.monospacedDigit().weight(.semibold))
                        }

                        if let breakUntil = session.breakUntil, vm.currentTime < breakUntil {
                            let breakLeft = max(0, breakUntil.timeIntervalSince(vm.currentTime))
                            HStack(spacing: 6) {
                                Image(systemName: "pause.circle.fill")
                                    .foregroundStyle(.orange)
                                if abs(breakUntil.timeIntervalSince(session.end)) < 1 {
                                    Text("Emergency break active for the remaining \(GoDuration.formatShort(breakLeft)) until session ends.")
                                } else {
                                    Text("Emergency break: \(GoDuration.formatCountdown(breakLeft)) remaining (resumes \(Formatters.deadlineString(breakUntil, relativeTo: vm.currentTime))).")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.orange)
                        }

                        // Expandable captured hosts list
                        let isExpanded = expandedSessionIDs.contains(session.id)
                        Button {
                            if isExpanded {
                                expandedSessionIDs.remove(session.id)
                            } else {
                                expandedSessionIDs.insert(session.id)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.caption2)
                                Text("\(session.policy.hosts.count) \(session.policy.mode == "allowlist" ? "allowed" : "blocked") host(s)")
                                    .font(.caption)
                                if session.policy.domainPF?.enabled == true {
                                    Text("• Domain PF enabled")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)

                        if isExpanded {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 6)], alignment: .leading, spacing: 6) {
                                ForEach(session.policy.hosts, id: \.self) { host in
                                    Text(host)
                                        .font(.caption.monospaced())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(
                                            RoundedRectangle(cornerRadius: 5)
                                                .fill(Color.primary.opacity(0.06))
                                        )
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Accepted Daemon Policy Summary

    private var acceptedConfigSummaryCard: some View {
        CardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Accepted Daemon Policy")
                        .font(.headline)
                    Spacer()
                    if vm.differsFromDaemonConfig {
                        StatusPill(text: "Local edits pending reload", color: .orange)
                    }
                    Button("Edit Policy") {
                        vm.selectedTab = .policy
                    }
                    .buttonStyle(.borderless)
                }

                if let cfg = vm.daemonState?.config {
                    HStack(spacing: 24) {
                        summaryStat(label: "Mode", value: cfg.mode.capitalized)
                        summaryStat(label: "Hosts", value: "\(cfg.hosts.count)")
                        summaryStat(label: "Schedules", value: "\(cfg.scheduleList.filter(\.isEnabled).count) enabled / \(cfg.scheduleList.count)")
                        summaryStat(label: "Timezone", value: cfg.timezone ?? "Local")
                        summaryStat(label: "Alerts", value: (cfg.alerts?.enabled == true) ? "Enabled" : "Disabled")
                    }
                }
            }
        }
    }

    private func summaryStat(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.medium))
        }
    }
}
