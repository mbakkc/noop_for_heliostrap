import HelioProtocol
import SwiftUI

struct AlarmsView: View {
    @Environment(AppModel.self) private var model
    @State private var alarms: [StrapAlarm] = []
    @State private var support: AlarmSupport?
    @State private var editing: StrapAlarm?
    @State private var problem: String?
    @State private var isLoading = false

    var body: some View {
        List {
            if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle.fill") } }
            Section {
                ForEach(alarms) { alarm in
                    HStack {
                        Button { editing = alarm } label: {
                            VStack(alignment: .leading) {
                                Text(alarm.time).font(.title2.monospacedDigit())
                                Text(alarm.repeats + (alarm.isSmart ? " · smart" : "")).font(.caption).foregroundStyle(Theme.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        Toggle(alarm.time, isOn: Binding { alarm.isEnabled } set: { isOn in
                            var changed = alarm
                            changed.isEnabled = isOn
                            Task { await save(changed) }
                        })
                        .labelsHidden()
                    }
                }
                .onDelete { offsets in
                    let removed = offsets.map { alarms[$0].index }
                    Task { await change { for index in removed { try await model.strap.deleteAlarm(index) } } }
                }
                if alarms.isEmpty, support != nil { Text("No alarms").foregroundStyle(Theme.secondary) }
            } footer: {
                Text("Alarms live on the strap and buzz without your phone.")
            }
        }
        .overlay { if !model.strap.isReady { Empty(text: "Connect your strap to see its alarms", symbol: "alarm") } }
        .navigationTitle("Alarms")
        .toolbar {
            Button("Add alarm", systemImage: "plus") {
                let used = Set(alarms.map(\.index))
                if let support, let free = (0..<support.maxCount).first(where: { !used.contains($0) }) {
                    editing = StrapAlarm(index: free, hour: 7, minute: 0, days: StrapAlarm.weekdays)
                }
            }
            .disabled(isLoading || support.map { alarms.count >= $0.maxCount } ?? true)
        }
        .sheet(item: $editing) { alarm in
            AlarmEditor(alarm: alarm, hasSmart: support?.hasSmart == true) { changed in Task { await save(changed) } }
        }
        .task(id: model.strap.isReady) { if model.strap.isReady { await change {} } }
    }

    private func save(_ alarm: StrapAlarm) async {
        guard let support else { return }
        let isNew = !alarms.contains { $0.index == alarm.index }
        await change { try await model.strap.save(alarm, isNew: isNew, support: support) }
    }

    /// Does something, then shows what the strap really has.
    private func change(_ action: () async throws -> Void) async {
        isLoading = true
        defer { isLoading = false }
        problem = nil
        do { try await action() } catch { problem = error.localizedDescription }
        do {
            let result = try await model.strap.alarms()
            support = result.support
            alarms = result.alarms.sorted { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
        } catch { problem = error.localizedDescription }
    }
}

private extension StrapAlarm {
    var time: String {
        (Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now).time
    }

    var repeats: String {
        switch days {
        case 0: "Once"
        case Self.everyDay: "Every day"
        case Self.weekdays: "Weekdays"
        case Self.weekend: "Weekends"
        default: (0..<7).filter { days >> $0 & 1 == 1 }.map { Self.dayNames[$0] }.joined(separator: " ")
        }
    }

    /// Monday first, like the strap.
    static let dayNames: [String] = {
        let names = Calendar.current.shortWeekdaySymbols
        return Array(names[1...]) + [names[0]]
    }()
}

private struct AlarmEditor: View {
    @State var alarm: StrapAlarm
    let hasSmart: Bool
    let onSave: (StrapAlarm) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Time", selection: Binding {
                    Calendar.current.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: .now) ?? .now
                } set: {
                    alarm.hour = Calendar.current.component(.hour, from: $0)
                    alarm.minute = Calendar.current.component(.minute, from: $0)
                }, displayedComponents: .hourAndMinute)
                .datePickerStyle(.wheel).labelsHidden()
                Section("Repeat") {
                    ForEach(0..<7, id: \.self) { day in
                        Toggle(StrapAlarm.dayNames[day], isOn: Binding { alarm.days >> day & 1 == 1 } set: { _ in alarm.days ^= 1 << day })
                    }
                }
                if hasSmart {
                    Section {
                        Toggle("Smart wake", isOn: $alarm.isSmart)
                    } footer: { Text("May buzz a little early, in lighter sleep.") }
                }
            }
            .navigationTitle("Alarm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        alarm.isEnabled = true
                        onSave(alarm)
                        dismiss()
                    }
                }
            }
        }
    }
}
