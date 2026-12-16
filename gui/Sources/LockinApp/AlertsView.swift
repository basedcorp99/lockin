import SwiftUI
import LockinCore

struct AlertsView: View {
    @EnvironmentObject private var vm: LockinViewModel
    @Binding var showingRawJSON: Bool

    private let intervalPresets = ["2m", "5m", "10m", "15m", "30m", "1h"]
    private let durationPresets = ["30m", "45m", "1h", "1h30m", "2h"]

    var body: some View {
        VStack(spacing: 0) {
            ConfigSyncBar(showingRawJSON: $showingRawJSON)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    detectorStatusCard
                    alertSettingsCard
                }
                .padding(20)
            }
        }
        .navigationTitle("Alerts")
        .onAppear {
            Task { await vm.refreshStatus(includeNativePermission: true) }
        }
    }

    // MARK: - Live Detector & Permission Card

    private var detectorStatusCard: some View {
        CardContainer {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notification Permission & Detector Health")
                            .font(.headline)
                        Text("Connection-based reminders run only while unlocked and never store browsing history.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await vm.refreshStatus(includeNativePermission: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Refresh alert & notification status")
                }

                Divider()

                // Permission row
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("macOS Notification Permission")
                            .font(.subheadline.weight(.medium))
                        permissionBadge
                    }
                    Spacer()
                    Button("Request Permission") {
                        Task { await vm.authorizeAlerts() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isBusy)

                    Button("System Settings…") {
                        vm.openNotificationSettings()
                    }
                    .buttonStyle(.bordered)
                }

                if let status = vm.alertStatus {
                    Divider()

                    LazyVGrid(columns: [
                        GridItem(.flexible(), alignment: .leading),
                        GridItem(.flexible(), alignment: .leading),
                        GridItem(.flexible(), alignment: .leading)
                    ], spacing: 12) {
                        metricCell(
                            title: "Detector",
                            value: status.enabled ? "Enabled" : "Disabled",
                            color: status.enabled ? .green : .secondary
                        )
                        metricCell(
                            title: "Pending Reminder",
                            value: status.pending ? "Yes" : "No",
                            color: status.pending ? .orange : .secondary
                        )
                        metricCell(
                            title: "Last Match",
                            value: status.lastMatch.map { $0 ? "Matched" : "Clear" } ?? "—",
                            color: status.lastMatch == true ? .orange : .secondary
                        )
                        metricCell(
                            title: "Last Check",
                            value: status.lastCheck.map { Formatters.deadlineString($0, relativeTo: vm.currentTime) } ?? "—"
                        )
                        metricCell(
                            title: "Next Check",
                            value: status.nextCheck.map { Formatters.deadlineString($0, relativeTo: vm.currentTime) } ?? "—"
                        )
                        metricCell(
                            title: "Ignored Until",
                            value: status.ignoredUntil.map { Formatters.deadlineString($0, relativeTo: vm.currentTime) } ?? "Not paused",
                            color: status.ignoredUntil != nil ? .orange : .secondary
                        )
                    }

                    if let lastErr = status.lastError, !lastErr.isEmpty {
                        Label("Detector error: \(lastErr)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if let delivErr = status.deliveryError, !delivErr.isEmpty {
                        Label("Notification delivery error: \(delivErr)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private var permissionBadge: some View {
        let perm = vm.effectiveNotificationPermission
        switch perm {
        case "authorized":
            return StatusPill(text: "Authorized", color: .green, icon: "checkmark.circle.fill")
        case "denied":
            return StatusPill(text: "Denied (enable in System Settings)", color: .red, icon: "xmark.circle.fill")
        case "not_determined":
            return StatusPill(text: "Not Requested Yet", color: .orange, icon: "questionmark.circle.fill")
        case "provisional", "ephemeral":
            return StatusPill(text: perm.capitalized, color: .blue, icon: "bell.fill")
        default:
            return StatusPill(text: perm.capitalized, color: .secondary)
        }
    }

    private func metricCell(title: String, value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospacedDigit().weight(.medium))
                .foregroundStyle(color)
        }
    }

    // MARK: - Alert Configuration Editor

    private var alertSettingsCard: some View {
        let enabledBinding = Binding<Bool>(
            get: { vm.draftConfig.alerts?.enabled ?? false },
            set: { val in
                var a = vm.draftConfig.alerts ?? AlertConfig()
                a.enabled = val
                vm.draftConfig.alerts = a
            }
        )
        let intervalBinding = Binding<String>(
            get: { vm.draftConfig.alerts?.interval ?? AlertConfig.defaultInterval },
            set: { val in
                var a = vm.draftConfig.alerts ?? AlertConfig()
                a.interval = val
                vm.draftConfig.alerts = a
            }
        )
        let sessionDurBinding = Binding<String>(
            get: { vm.draftConfig.alerts?.sessionDuration ?? AlertConfig.defaultSessionDuration },
            set: { val in
                var a = vm.draftConfig.alerts ?? AlertConfig()
                a.sessionDuration = val
                vm.draftConfig.alerts = a
            }
        )
        let messageBinding = Binding<String>(
            get: { vm.draftConfig.alerts?.message ?? AlertConfig.defaultMessage },
            set: { val in
                var a = vm.draftConfig.alerts ?? AlertConfig()
                a.message = val
                vm.draftConfig.alerts = a
            }
        )

        return CardContainer {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: enabledBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable Connection-Based Reminders")
                            .font(.headline)
                        Text("Periodically checks active network sockets while unlocked and sends a native notification if distracting activity is detected.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)

                Divider()

                // Sampling Interval
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sampling Interval (1m – 24h)")
                        .font(.subheadline.weight(.medium))
                    HStack(spacing: 8) {
                        TextField("10m", text: intervalBinding)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 110)

                        ForEach(intervalPresets, id: \.self) { p in
                            SelectableChipButton(
                                title: p,
                                isSelected: intervalBinding.wrappedValue == p,
                                compact: true
                            ) {
                                intervalBinding.wrappedValue = p
                            }
                        }
                    }
                }

                // Notification action duration
                VStack(alignment: .leading, spacing: 6) {
                    Text("Quick-Start Session Duration (Notification Action)")
                        .font(.subheadline.weight(.medium))
                    HStack(spacing: 8) {
                        TextField("1h", text: sessionDurBinding)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 110)

                        ForEach(durationPresets, id: \.self) { p in
                            SelectableChipButton(
                                title: p,
                                isSelected: sessionDurBinding.wrappedValue == p,
                                compact: true
                            ) {
                                sessionDurBinding.wrappedValue = p
                            }
                        }
                    }
                }

                // Custom message
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Reminder Message")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(messageBinding.wrappedValue.count)/500")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(messageBinding.wrappedValue.count > 500 ? .red : .secondary)
                        Button("Reset Default") {
                            messageBinding.wrappedValue = AlertConfig.defaultMessage
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                    TextField("Notification text", text: messageBinding, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                }
            }
        }
    }
}
