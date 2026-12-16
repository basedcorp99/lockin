import SwiftUI
import AppKit
import LockinCore

@main
struct LockinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = LockinViewModel()

    var body: some Scene {
        Window("Lockin", id: "main") {
            MainContentView()
                .environmentObject(viewModel)
                .frame(minWidth: 840, minHeight: 580)
        }
        .defaultSize(width: 960, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Lockin") {
                Button("Refresh Status") {
                    Task { await viewModel.refreshStatus(includeNativePermission: true) }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Reload Config from Disk") {
                    Task { await viewModel.reloadDiskConfigToDaemon() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("Session") { viewModel.selectedTab = .session }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Hosts & Policy") { viewModel.selectedTab = .policy }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Schedules") { viewModel.selectedTab = .schedules }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Alerts") { viewModel.selectedTab = .alerts }
                    .keyboardShortcut("4", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarPopoverView()
                .environmentObject(viewModel)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: viewModel.menuBarIcon)
                if !viewModel.menuBarTitle.isEmpty {
                    Text(viewModel.menuBarTitle)
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar when the main window is closed.
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
            }
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }
}

struct MainContentView: View {
    @EnvironmentObject private var vm: LockinViewModel
    @State private var showingRawJSON = false

    var body: some View {
        NavigationSplitView {
            List(SidebarTab.allCases, selection: $vm.selectedTab) { tab in
                SidebarRow(tab: tab)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 195, ideal: 215, max: 250)
            .safeAreaInset(edge: .bottom) {
                SidebarDaemonFooter()
            }
        } detail: {
            VStack(spacing: 0) {
                if let banner = vm.banner {
                    BannerStrip(banner: banner) {
                        vm.dismissBanner()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                Group {
                    switch vm.selectedTab {
                    case .session:
                        SessionView()
                    case .policy:
                        PolicyEditorView(showingRawJSON: $showingRawJSON)
                    case .schedules:
                        SchedulesEditorView(showingRawJSON: $showingRawJSON)
                    case .alerts:
                        AlertsView(showingRawJSON: $showingRawJSON)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(.easeInOut(duration: 0.2), value: vm.banner?.id)
        }
        .sheet(isPresented: $showingRawJSON) {
            RawJSONSheet()
                .environmentObject(vm)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !vm.isConfigDirty {
                vm.loadConfigFromDisk(silent: true)
            }
            Task { await vm.refreshStatus(includeNativePermission: true) }
        }
    }
}

private struct SidebarRow: View {
    @EnvironmentObject private var vm: LockinViewModel
    let tab: SidebarTab

    var body: some View {
        HStack {
            Label(tab.rawValue, systemImage: tab.systemImage)
            Spacer()
            if tab == .session && vm.isLockedIn {
                Circle()
                    .fill(vm.anySessionOnBreak ? Color.orange : Color.green)
                    .frame(width: 8, height: 8)
            } else if sectionHasPendingChanges {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.vertical, 2)
    }

    private var sectionHasPendingChanges: Bool {
        guard let baseline = (vm.savedDiskConfig ?? vm.daemonState?.config)?.normalizedForComparison() else {
            return false
        }
        let current = vm.draftConfig.normalizedForComparison()
        switch tab {
        case .session:
            return false
        case .policy:
            return current.mode != baseline.mode
                || current.hosts != baseline.hosts
                || current.domainPF != baseline.domainPF
                || current.timezone != baseline.timezone
        case .schedules:
            return current.schedules != baseline.schedules
        case .alerts:
            return current.alerts != baseline.alerts
        }
    }
}

private struct SidebarDaemonFooter: View {
    @EnvironmentObject private var vm: LockinViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(statusTitle)
                        .font(.caption.weight(.medium))
                    if let last = vm.lastRefresh {
                        Text("Synced \(Formatters.shortTime.string(from: last))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    Task { await vm.refreshStatus(includeNativePermission: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Refresh daemon status (⌘R)")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
    }

    private var statusColor: Color {
        if !vm.daemonConnected { return .red }
        if vm.enforcementError != nil { return .orange }
        if vm.anySessionOnBreak { return .orange }
        if vm.isLockedIn { return .green }
        return .secondary
    }

    private var statusTitle: String {
        if !vm.daemonConnected { return "Daemon offline" }
        if vm.enforcementError != nil { return "Enforcement error" }
        if vm.anySessionOnBreak { return "Emergency break" }
        if vm.isLockedIn { return "Locked in" }
        return "Daemon ready"
    }
}
