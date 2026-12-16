import SwiftUI
import AppKit
import LockinCore

struct MenuBarPopoverView: View {
    @EnvironmentObject private var vm: LockinViewModel
    @Environment(\.openWindow) private var openWindow

    @State private var quickDuration: String = "1h"
    @State private var confirmBreakArmed: Bool = false

    private let quickPresets = ["25m", "45m", "1h", "2h"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: vm.menuBarIcon)
                    .font(.title3)
                    .foregroundStyle(headerColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(headerTitle)
                        .font(.headline)
                    if let sub = headerSubtitle {
                        Text(sub)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if vm.isLockedIn {
                    Text(GoDuration.formatCountdown(
                        vm.activeBreakRemainingSeconds ?? vm.overallRemainingSeconds
                    ))
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(vm.activeBreakRemainingSeconds != nil ? .orange : .primary)
                }
            }

            if let banner = vm.banner {
                HStack(spacing: 6) {
                    Image(systemName: banner.kind == .error ? "xmark.octagon.fill" : (banner.kind == .warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                        .font(.caption)
                        .foregroundStyle(banner.kind == .error ? .red : (banner.kind == .warning ? .orange : .green))
                    Text(banner.message)
                        .font(.caption)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        vm.dismissBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill((banner.kind == .error ? Color.red : (banner.kind == .warning ? Color.orange : Color.green)).opacity(0.12))
                )
            }

            if !vm.daemonConnected {
                Text(vm.daemonError ?? "Daemon not reachable.")
                    .font(.caption)
                    .foregroundStyle(.red)
                Button("Retry") {
                    Task { await vm.refreshStatus() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                if let enf = vm.enforcementError {
                    Label(enf, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                }

                // Active sessions summary
                if !vm.activeSessions.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(vm.activeSessions) { session in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(session.displayName)
                                        .font(.caption.weight(.semibold))
                                    Text("Ends \(Formatters.deadlineString(session.end, relativeTo: vm.currentTime)) • \(session.policy.mode)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(GoDuration.formatCountdown(max(0, session.end.timeIntervalSince(vm.currentTime))))
                                    .font(.caption.monospacedDigit())
                            }
                        }
                    }

                    // Emergency Break (two-step inline confirmation for popover safety)
                    if vm.canTakeEmergencyBreak {
                        if confirmBreakArmed {
                            HStack(spacing: 8) {
                                Button("Confirm 3m Break") {
                                    confirmBreakArmed = false
                                    Task { await vm.takeEmergencyBreak() }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                                .controlSize(.small)

                                Button("Cancel") {
                                    confirmBreakArmed = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        } else {
                            Button {
                                confirmBreakArmed = true
                            } label: {
                                Label("Take 3m Emergency Break", systemImage: "pause.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(vm.isBusy)
                        }
                    } else if let reason = vm.breakUnavailableReason {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                // Quick start manual session (when no manual session active)
                if vm.manualSession == nil {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Start Manual Lock-in")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 6) {
                            ForEach(quickPresets, id: \.self) { p in
                                SelectableChipButton(
                                    title: p,
                                    isSelected: quickDuration.trimmingCharacters(in: .whitespaces) == p,
                                    compact: true
                                ) {
                                    quickDuration = p
                                }
                            }
                        }

                        HStack(spacing: 6) {
                            TextField("e.g. 90m", text: $quickDuration)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                                .onSubmit {
                                    Task { await vm.startManualSession(durationText: quickDuration) }
                                }

                            Button("Lock In") {
                                Task { await vm.startManualSession(durationText: quickDuration) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(vm.isBusy || (try? GoDuration.parseNanoseconds(quickDuration)) == nil)
                        }
                    }
                }
            }

            Divider()

            // Footer controls
            HStack {
                Button("Open Lockin") {
                    openMainWindow()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Reload") {
                    Task { await vm.reloadDiskConfigToDaemon() }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(!vm.daemonConnected || vm.isBusy)

                Spacer()

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 310)
        .onDisappear {
            confirmBreakArmed = false
        }
    }

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private var headerColor: Color {
        if !vm.daemonConnected { return .red }
        if vm.enforcementError != nil { return .orange }
        if vm.anySessionOnBreak { return .orange }
        if vm.isLockedIn { return .green }
        return .secondary
    }

    private var headerTitle: String {
        if !vm.daemonConnected { return "Daemon Offline" }
        if vm.anySessionOnBreak { return "Emergency Break" }
        if vm.isLockedIn { return "Locked In" }
        return "Lockin — Unlocked"
    }

    private var headerSubtitle: String? {
        if !vm.daemonConnected { return nil }
        if let breakLeft = vm.activeBreakRemainingSeconds {
            let resumes = vm.currentTime.addingTimeInterval(breakLeft)
            return "Resumes \(Formatters.deadlineString(resumes, relativeTo: vm.currentTime))"
        }
        if let primary = vm.primarySession {
            return "Ends \(Formatters.deadlineString(primary.end, relativeTo: vm.currentTime))"
        }
        if let cfg = vm.daemonState?.config {
            return "\(cfg.mode.capitalized) • \(cfg.hosts.count) host(s)"
        }
        return nil
    }
}
