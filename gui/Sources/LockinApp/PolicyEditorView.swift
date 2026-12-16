import SwiftUI
import LockinCore

struct PolicyEditorView: View {
    @EnvironmentObject private var vm: LockinViewModel
    @Binding var showingRawJSON: Bool

    @State private var newHostInput: String = ""
    @State private var hostInputError: String?
    @State private var searchQuery: String = ""
    @State private var newExcludeInput: String = ""
    @State private var excludeError: String?

    private static let presetTimezones = [
        "Local", "UTC",
        "America/New_York", "America/Chicago", "America/Denver", "America/Los_Angeles",
        "Europe/London", "Europe/Paris", "Europe/Berlin", "Europe/Rome", "Europe/Amsterdam",
        "Asia/Tokyo", "Asia/Singapore", "Asia/Dubai", "Australia/Sydney"
    ]
    private static let customTimezoneTag = "__custom__"

    var body: some View {
        VStack(spacing: 0) {
            ConfigSyncBar(showingRawJSON: $showingRawJSON)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    modeCard
                    hostsCard
                    if vm.draftConfig.mode == "blocklist" {
                        domainPFCard
                    }
                    timezoneCard
                }
                .padding(20)
            }
        }
        .navigationTitle("Hosts & Policy")
    }

    // MARK: - Mode Card

    private var modeCard: some View {
        CardContainer {
            VStack(alignment: .leading, spacing: 10) {
                Text("Policy Mode")
                    .font(.headline)

                Picker("Mode", selection: Binding(
                    get: { vm.draftConfig.mode },
                    set: { newMode in
                        vm.draftConfig.mode = newMode
                        if newMode == "allowlist" {
                            vm.draftConfig.domainPF = nil
                        }
                    }
                )) {
                    Text("Blocklist").tag("blocklist")
                    Text("Allowlist").tag("allowlist")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)

                if vm.draftConfig.mode == "blocklist" {
                    Text("Blocks listed DNS names (and their www. variants), IP addresses, and CIDRs. Requires at least one host.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Permits only listed destinations (plus DNS, DHCP, and loopback). An empty allowlist blocks all non-exempt outbound destinations.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Hosts Card

    private var hostsCard: some View {
        CardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(vm.draftConfig.mode == "allowlist" ? "Allowed Hosts" : "Blocked Hosts")
                        .font(.headline)
                    StatusPill(text: "\(vm.draftConfig.hosts.count)", color: .secondary)
                    Spacer()
                    if vm.draftConfig.hosts.count > 5 {
                        TextField("Filter…", text: $searchQuery)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                    }
                }

                // Add host bar (supports single or comma/space/newline separated)
                HStack(spacing: 8) {
                    TextField("Add domain, IP, or CIDR (e.g. youtube.com, 203.0.113.0/24)", text: $newHostInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .onChange(of: newHostInput) { _ in hostInputError = nil }
                        .onSubmit { addHostsFromInput() }

                    Button("Add") {
                        addHostsFromInput()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let hostInputError {
                    Text(hostInputError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                let displayedHosts = filteredHosts
                if displayedHosts.isEmpty {
                    Text(vm.draftConfig.hosts.isEmpty ? "No hosts configured." : "No hosts match \"\(searchQuery)\".")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(displayedHosts, id: \.self) { host in
                            hostRow(host)
                            if host != displayedHosts.last {
                                Divider()
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }

                Text("Tip: You can paste multiple comma- or space-separated hosts at once. DNS names automatically include their www. variant; list other subdomains explicitly.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var filteredHosts: [String] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vm.draftConfig.hosts }
        return vm.draftConfig.hosts.filter { $0.lowercased().contains(q) }
    }

    private func hostRow(_ host: String) -> some View {
        let kind = LockinValidator.classifyHost(host)
        let pfEnabled = vm.draftConfig.mode == "blocklist" && (vm.draftConfig.domainPF?.enabled == true)
        let isExcluded = vm.draftConfig.domainPF?.excludeList.contains(host) ?? false

        return HStack(spacing: 10) {
            Text(host)
                .font(.body.monospaced())
                .textSelection(.enabled)

            StatusPill(
                text: kind.badgeLabel,
                color: kind == .domain ? .blue : (kind == .cidr ? .purple : .teal)
            )

            Spacer()

            if pfEnabled && kind == .domain {
                SelectableChipButton(
                    title: isExcluded ? "Hosts-only" : "Hosts + PF",
                    isSelected: isExcluded,
                    activeColor: .orange,
                    compact: true
                ) {
                    toggleDomainPFExclusion(host)
                }
                .help("Toggle whether this domain is excluded from domain_pf firewall resolution")
            }

            Button(role: .destructive) {
                removeHost(host)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove \(host)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func addHostsFromInput() {
        let separators = CharacterSet(charactersIn: ",;\n\r\t ")
        let tokens = newHostInput
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else { return }

        var added: [String] = []
        for token in tokens {
            switch LockinValidator.normalizeHost(token) {
            case .success(let normalized):
                if !vm.draftConfig.hosts.contains(normalized) && !added.contains(normalized) {
                    added.append(normalized)
                }
            case .failure(let err):
                hostInputError = err.localizedDescription
                return
            }
        }

        vm.draftConfig.hosts.append(contentsOf: added)
        newHostInput = ""
        hostInputError = nil
    }

    private func removeHost(_ host: String) {
        vm.draftConfig.hosts.removeAll { $0 == host }
    }

    private func toggleDomainPFExclusion(_ host: String) {
        var pf = vm.draftConfig.domainPF ?? DomainPFConfig(enabled: true, exclude: [])
        var list = pf.excludeList
        if let idx = list.firstIndex(of: host) {
            list.remove(at: idx)
        } else {
            list.append(host)
        }
        pf.exclude = list.isEmpty ? nil : list
        vm.draftConfig.domainPF = pf
    }

    // MARK: - Domain PF Card

    private var domainPFCard: some View {
        let pfEnabledBinding = Binding<Bool>(
            get: { vm.draftConfig.domainPF?.enabled ?? false },
            set: { enabled in
                var pf = vm.draftConfig.domainPF ?? DomainPFConfig(enabled: enabled, exclude: nil)
                pf.enabled = enabled
                vm.draftConfig.domainPF = pf
            }
        )

        return CardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: pfEnabledBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Domain-Derived PF Firewall Blocking (domain_pf)")
                            .font(.headline)
                        Text("Also resolve blocklist domains into PF IP blocks to evict established TCP and UDP/QUIC connections. Reload applies immediately to running blocklist sessions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)

                if vm.draftConfig.domainPF?.enabled == true || !(vm.draftConfig.domainPF?.excludeList.isEmpty ?? true) {
                    Divider()

                    Text("Excluded Domains (Hosts-only)")
                        .font(.subheadline.weight(.medium))

                    HStack(spacing: 8) {
                        TextField("Add DNS name to keep /etc/hosts-only (e.g. shared.example)", text: $newExcludeInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .onChange(of: newExcludeInput) { _ in excludeError = nil }
                            .onSubmit { addExcludeDomain() }

                        Button("Exclude") {
                            addExcludeDomain()
                        }
                        .disabled(newExcludeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let excludeError {
                        Text(excludeError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    let excludes = vm.draftConfig.domainPF?.excludeList ?? []
                    if !excludes.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(excludes, id: \.self) { domain in
                                HStack(spacing: 6) {
                                    Text(domain)
                                        .font(.caption.monospaced())
                                    Spacer()
                                    Button {
                                        var pf = vm.draftConfig.domainPF ?? DomainPFConfig(enabled: true, exclude: [])
                                        var list = pf.excludeList
                                        list.removeAll { $0 == domain }
                                        pf.exclude = list.isEmpty ? nil : list
                                        vm.draftConfig.domainPF = pf
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.12)))
                            }
                        }
                    }
                }
            }
        }
    }

    private func addExcludeDomain() {
        let raw = newExcludeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        switch LockinValidator.normalizeHost(raw) {
        case .failure(let err):
            excludeError = err.localizedDescription
        case .success(let normalized):
            guard LockinValidator.classifyHost(normalized) == .domain else {
                excludeError = "\"\(raw)\" is not a DNS name (IPs and CIDRs cannot be excluded in domain_pf)."
                return
            }
            var pf = vm.draftConfig.domainPF ?? DomainPFConfig(enabled: true, exclude: [])
            var list = pf.excludeList
            if !list.contains(normalized) {
                list.append(normalized)
            }
            pf.exclude = list
            vm.draftConfig.domainPF = pf
            newExcludeInput = ""
            excludeError = nil
        }
    }

    // MARK: - Timezone Card

    private var timezoneCard: some View {
        let tzBinding = Binding<String>(
            get: { vm.draftConfig.timezone ?? "Local" },
            set: { vm.draftConfig.timezone = $0 }
        )
        let pickerBinding = Binding<String>(
            get: {
                let current = vm.draftConfig.timezone ?? "Local"
                return Self.presetTimezones.contains(current) ? current : Self.customTimezoneTag
            },
            set: { selected in
                if selected != Self.customTimezoneTag {
                    vm.draftConfig.timezone = selected
                }
            }
        )

        return CardContainer {
            VStack(alignment: .leading, spacing: 10) {
                Text("Schedule Timezone")
                    .font(.headline)

                HStack(spacing: 12) {
                    Picker("Preset", selection: pickerBinding) {
                        ForEach(Self.presetTimezones, id: \.self) { tz in
                            Text(tz).tag(tz)
                        }
                        if pickerBinding.wrappedValue == Self.customTimezoneTag {
                            Divider()
                            Text("Custom").tag(Self.customTimezoneTag)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)

                    TextField("Or enter IANA timezone (e.g. Europe/Berlin)", text: tzBinding)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                }

                Text("Omitted or \"Local\" uses the machine's timezone at daemon startup. Use an explicit IANA timezone for predictable travel behavior.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
