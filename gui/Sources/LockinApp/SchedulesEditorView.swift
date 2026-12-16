import SwiftUI
import LockinCore

struct SchedulesEditorView: View {
    @EnvironmentObject private var vm: LockinViewModel
    @Binding var showingRawJSON: Bool

    @State private var editingSchedule: Schedule?
    @State private var editingOriginalID: String?
    @State private var showingNewSheet = false

    var body: some View {
        VStack(spacing: 0) {
            ConfigSyncBar(showingRawJSON: $showingRawJSON)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Focus Schedules")
                                .font(.title3.weight(.semibold))
                            Text("Weekly recurring windows or one-time absolute blocks. Timezone: \(vm.draftConfig.timezone ?? "Local").")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            showingNewSheet = true
                        } label: {
                            Label("Add Schedule", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    let schedules = vm.draftConfig.scheduleList
                    if schedules.isEmpty {
                        CardContainer {
                            VStack(spacing: 10) {
                                Image(systemName: "calendar.badge.clock")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                                Text("No schedules configured")
                                    .font(.headline)
                                Text("Add a weekly schedule (such as weekday work hours) or a one-time focus window.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("Add Schedule") {
                                    showingNewSheet = true
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                        }
                    } else {
                        ForEach(schedules) { schedule in
                            scheduleCard(schedule)
                        }
                    }
                }
                .padding(20)
            }
        }
        .navigationTitle("Schedules")
        .sheet(isPresented: $showingNewSheet) {
            ScheduleEditorSheet(
                existing: nil,
                existingIDs: Set(vm.draftConfig.scheduleList.map(\.id))
            ) { created in
                var list = vm.draftConfig.scheduleList
                list.append(created)
                vm.draftConfig.schedules = list
            }
        }
        .sheet(item: $editingSchedule) { schedule in
            ScheduleEditorSheet(
                existing: schedule,
                existingIDs: Set(vm.draftConfig.scheduleList.map(\.id).filter { $0 != editingOriginalID })
            ) { updated in
                var list = vm.draftConfig.scheduleList
                if let orig = editingOriginalID, let idx = list.firstIndex(where: { $0.id == orig }) {
                    list[idx] = updated
                } else {
                    list.append(updated)
                }
                vm.draftConfig.schedules = list
            }
        }
    }

    private func scheduleCard(_ schedule: Schedule) -> some View {
        CardContainer {
            HStack(alignment: .center, spacing: 14) {
                Toggle("", isOn: Binding(
                    get: { schedule.isEnabled },
                    set: { newVal in
                        var list = vm.draftConfig.scheduleList
                        if let idx = list.firstIndex(where: { $0.id == schedule.id }) {
                            list[idx].enabled = newVal
                            vm.draftConfig.schedules = list
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(schedule.id)
                            .font(.headline.monospaced())
                            .foregroundStyle(schedule.isEnabled ? .primary : .secondary)

                        StatusPill(
                            text: schedule.isOneTime ? "One-time" : "Weekly",
                            color: schedule.isOneTime ? .purple : .blue
                        )

                        if schedule.isOvernight {
                            StatusPill(text: "Overnight", color: .indigo, icon: "moon.fill")
                        }

                        if !schedule.isEnabled {
                            StatusPill(text: "Disabled", color: .secondary)
                        }
                    }

                    if schedule.isOneTime {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(formatRFC3339Display(schedule.from)) → \(formatRFC3339Display(schedule.until))")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(spacing: 10) {
                            HStack(spacing: 4) {
                                let activeDays = Set(schedule.days ?? [])
                                ForEach(LockinValidator.orderedWeekdays, id: \.self) { day in
                                    let active = activeDays.contains(day)
                                    Button {
                                        toggleDay(day, in: schedule.id)
                                    } label: {
                                        Text(LockinValidator.weekdayShort[day] ?? day)
                                            .font(.caption2.weight(.semibold))
                                            .frame(width: 24, height: 24)
                                            .foregroundStyle(active ? Color.white : Color.secondary)
                                            .background(
                                                Circle()
                                                    .fill(active ? (schedule.isEnabled ? Color.accentColor : Color.secondary) : Color.primary.opacity(0.08))
                                            )
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Toggle \(LockinValidator.weekdayLabels[day] ?? day)")
                                }
                            }

                            Text("\(schedule.start ?? "--:--") → \(schedule.end ?? "--:--")")
                                .font(.callout.monospaced())
                                .foregroundStyle(schedule.isEnabled ? .primary : .secondary)
                        }
                    }
                }

                Spacer()

                Button("Edit") {
                    editingOriginalID = schedule.id
                    editingSchedule = schedule
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    var list = vm.draftConfig.scheduleList
                    list.removeAll { $0.id == schedule.id }
                    vm.draftConfig.schedules = list
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Delete schedule \(schedule.id)")
            }
        }
    }

    private func toggleDay(_ day: String, in scheduleID: String) {
        var list = vm.draftConfig.scheduleList
        guard let idx = list.firstIndex(where: { $0.id == scheduleID }) else { return }
        var days = Set(list[idx].days ?? [])
        if days.contains(day) {
            days.remove(day)
        } else {
            days.insert(day)
        }
        list[idx].days = LockinValidator.orderedWeekdays.filter { days.contains($0) }
        vm.draftConfig.schedules = list
    }

    private func formatRFC3339Display(_ raw: String?) -> String {
        guard let raw, let date = RFC3339Date.parse(raw) else { return raw ?? "—" }
        return Formatters.shortDateTime.string(from: date)
    }
}

struct ScheduleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existing: Schedule?
    let existingIDs: Set<String>
    let onSave: (Schedule) -> Void

    @State private var id: String
    @State private var enabled: Bool
    @State private var isOneTime: Bool
    @State private var selectedDays: Set<String>
    @State private var startTime: String
    @State private var endTime: String
    @State private var fromDate: Date
    @State private var untilDate: Date

    init(
        existing: Schedule?,
        existingIDs: Set<String>,
        onSave: @escaping (Schedule) -> Void
    ) {
        self.existing = existing
        self.existingIDs = existingIDs
        self.onSave = onSave

        if let existing {
            _id = State(initialValue: existing.id)
            _enabled = State(initialValue: existing.isEnabled)
            _isOneTime = State(initialValue: existing.isOneTime)
            if existing.isOneTime {
                let f = RFC3339Date.parse(existing.from ?? "") ?? Date().addingTimeInterval(3600)
                let u = RFC3339Date.parse(existing.until ?? "") ?? f.addingTimeInterval(3600)
                _selectedDays = State(initialValue: ["mon", "tue", "wed", "thu", "fri"])
                _startTime = State(initialValue: "09:00")
                _endTime = State(initialValue: "17:00")
                _fromDate = State(initialValue: f)
                _untilDate = State(initialValue: u)
            } else {
                _selectedDays = State(initialValue: Set(existing.days ?? []))
                _startTime = State(initialValue: existing.start ?? "09:00")
                _endTime = State(initialValue: existing.end ?? "17:00")
                _fromDate = State(initialValue: Date().addingTimeInterval(3600))
                _untilDate = State(initialValue: Date().addingTimeInterval(7200))
            }
        } else {
            _id = State(initialValue: "focus-\(Int(Date().timeIntervalSince1970) % 10000)")
            _enabled = State(initialValue: true)
            _isOneTime = State(initialValue: false)
            _selectedDays = State(initialValue: ["mon", "tue", "wed", "thu", "fri"])
            _startTime = State(initialValue: "09:00")
            _endTime = State(initialValue: "17:00")
            _fromDate = State(initialValue: Date().addingTimeInterval(3600))
            _untilDate = State(initialValue: Date().addingTimeInterval(7200))
        }
    }

    private var candidate: Schedule {
        if isOneTime {
            return Schedule(
                id: id.trimmingCharacters(in: .whitespacesAndNewlines),
                enabled: enabled,
                from: RFC3339Date.format(fromDate, timeZone: .current),
                until: RFC3339Date.format(untilDate, timeZone: .current)
            )
        } else {
            let ordered = LockinValidator.orderedWeekdays.filter { selectedDays.contains($0) }
            return Schedule(
                id: id.trimmingCharacters(in: .whitespacesAndNewlines),
                enabled: enabled,
                days: ordered,
                start: startTime.trimmingCharacters(in: .whitespacesAndNewlines),
                end: endTime.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    private var validationErrors: [String] {
        var errs = LockinValidator.validateSchedule(candidate)
        if existingIDs.contains(candidate.id) {
            errs.append("A schedule with ID \"\(candidate.id)\" already exists.")
        }
        return errs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(existing == nil ? "New Schedule" : "Edit Schedule")
                    .font(.title3.weight(.semibold))
                Spacer()
                Toggle("Enabled", isOn: $enabled)
                    .toggleStyle(.switch)
            }

            // General info card
            CardContainer {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Schedule ID")
                            .font(.subheadline.weight(.medium))
                        TextField("e.g. weekday-work", text: $id)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Schedule Type")
                            .font(.subheadline.weight(.medium))
                        Picker("Type", selection: $isOneTime) {
                            Text("Weekly Recurring").tag(false)
                            Text("One-time Window").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
            }

            // Timing card
            CardContainer {
                if isOneTime {
                    VStack(alignment: .leading, spacing: 12) {
                        DatePicker("From", selection: $fromDate, displayedComponents: [.date, .hourAndMinute])
                            .onChange(of: fromDate) { newFrom in
                                if untilDate <= newFrom {
                                    untilDate = newFrom.addingTimeInterval(3600)
                                }
                            }
                        DatePicker("Until", selection: $untilDate, displayedComponents: [.date, .hourAndMinute])
                        Text("One-time schedules are consumed once; reusing a completed ID will not replay it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Days")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                HStack(spacing: 6) {
                                    Button("Weekdays") {
                                        selectedDays = ["mon", "tue", "wed", "thu", "fri"]
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)

                                    Button("Weekends") {
                                        selectedDays = ["sat", "sun"]
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)

                                    Button("Every day") {
                                        selectedDays = Set(LockinValidator.orderedWeekdays)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)

                                    Button("Clear") {
                                        selectedDays = []
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }

                            HStack(spacing: 6) {
                                ForEach(LockinValidator.orderedWeekdays, id: \.self) { day in
                                    let active = selectedDays.contains(day)
                                    SelectableChipButton(
                                        title: LockinValidator.weekdayLabels[day] ?? day,
                                        isSelected: active,
                                        compact: false
                                    ) {
                                        if selectedDays.contains(day) {
                                            selectedDays.remove(day)
                                        } else {
                                            selectedDays.insert(day)
                                        }
                                    }
                                }
                            }
                        }

                        Divider()

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Start (24h)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                TextField("09:00", text: $startTime)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.body.monospaced())
                            }

                            Text("→")
                                .foregroundStyle(.secondary)
                                .padding(.top, 16)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("End (24h)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                TextField("17:00", text: $endTime)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.body.monospaced())
                            }
                        }

                        if candidate.isOvernight {
                            Label("End ≤ Start: this window runs overnight into the next calendar day.", systemImage: "moon.fill")
                                .font(.caption)
                                .foregroundStyle(.indigo)
                        } else {
                            Text("Days refer to the start day. Format: HH:MM or HH:MM:SS (24-hour).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let first = validationErrors.first {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                    Text(first)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Add Schedule" : "Save Changes") {
                    onSave(candidate)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!validationErrors.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
