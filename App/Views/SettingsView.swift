import HelioAnalytics
import HelioProtocol
import SwiftUI

struct StrapView: View {
    @Environment(AppModel.self) private var model
    @State private var problem: String?
    @State private var asksToForget = false

    var body: some View {
        let strap = model.strap
        List {
            Section {
                LabeledContent("Status", value: strap.status.text)
                if case .failed(let reason) = strap.status { Text(reason).foregroundStyle(Theme.secondary) }
                if let battery = strap.battery {
                    LabeledContent("Battery", value: "\(battery.level)%\(battery.isCharging ? ", charging" : "")")
                }
                LabeledContent("Last sync", value: strap.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                if let syncProblem = strap.syncProblem { Text(syncProblem).foregroundStyle(Theme.secondary) }
                if strap.isSyncing {
                    ProgressView("Syncing", value: strap.syncProgress)
                } else {
                    Button("Sync now") { Task { await strap.sync() } }.disabled(!strap.isReady)
                }
            } footer: {
                Text("The strap keeps minute-by-minute data for under two days, so sync at least once a day. This happens by itself while the app is open or in the background. Swiping the app away stops it.")
            }
            Section {
                Button(strap.isFinding ? "Stop buzzing" : "Find my strap") {
                    Task {
                        do { problem = nil; try await strap.toggleFind() } catch { problem = error.localizedDescription }
                    }
                }
                .disabled(!strap.isReady)
                if let problem { Text(problem).foregroundStyle(Theme.secondary) }
            }
            if model.mode == .strap {
                Section {
                    NavigationLink("Change auth key") { KeyView() }
                    Button("Forget strap", role: .destructive) { asksToForget = true }
                        .confirmationDialog("Forget this strap?", isPresented: $asksToForget, titleVisibility: .visible) {
                            Button("Forget strap", role: .destructive) { model.forgetStrap() }
                        } message: { Text("Removes the auth key from this iPhone. Your recorded data stays, and so does the strap's pairing with Zepp.") }
                }
            }
            Section { NavigationLink("Connection log") { LogView() } }
        }
        .navigationTitle("Strap")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LogView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let text = model.strap.logLines.joined(separator: "\n")
        ScrollView {
            Text(text.isEmpty ? "Nothing yet" : text).font(.caption.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("Connection log")
        .toolbar { ShareLink(item: text).disabled(text.isEmpty) }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var exported: [URL] = []
    @State private var exportProblem: String?
    @State private var asksToErase = false

    var body: some View {
        @Bindable var model = model
        let year = Calendar.current.component(.year, from: .now)
        Form {
            Section {
                Picker("Birth year", selection: $model.profile.birthYear) {
                    ForEach((year - 100...year - 10).reversed(), id: \.self) { Text(String($0)).tag($0) }
                }
                Toggle("I know my maximum heart rate", isOn: Binding { model.profile.measuredMaxHeartRate != nil } set: { isOn in
                    model.profile.measuredMaxHeartRate = isOn ? Int(model.profile.maxHeartRate(inYear: year)) : nil
                })
                if let maximum = model.profile.measuredMaxHeartRate {
                    Stepper("Maximum: \(maximum) bpm", value: Binding { maximum } set: { model.profile.measuredMaxHeartRate = $0 }, in: 120...230)
                }
                Stepper("Sleep goal: \(duration(model.profile.sleepGoalHours * 60))", value: $model.profile.sleepGoalHours, in: 5...11, step: 0.25)
                Stepper("Step goal: \(model.profile.stepGoal.formatted())", value: $model.profile.stepGoal, in: 1000...40000, step: 500)
            } header: { Text("You") } footer: {
                Text("Your age estimates your maximum heart rate, now \(model.profile.maxHeartRate(inYear: year).whole) bpm, which sets your zones and Effort.")
            }
            Section {
                if exported.isEmpty {
                    Button("Prepare CSV export") {
                        Task { do { exported = try await model.export() } catch { exportProblem = error.localizedDescription } }
                    }
                } else {
                    ShareLink("Share \(exported.count) CSV files", items: exported)
                }
                if let exportProblem { Text(exportProblem).foregroundStyle(Theme.secondary) }
                Button("Delete all recorded data", role: .destructive) { asksToErase = true }
                    .confirmationDialog("Delete everything recorded?", isPresented: $asksToErase, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) { Task { await model.eraseData() } }
                    } message: { Text("This can't be undone. The next sync only brings back what the strap still holds.") }
            } header: { Text("Your data") } footer: {
                Text("Everything is stored on this iPhone, and in your iPhone's own backup if you make one. The app makes no network connections.")
            }
            Section("About") {
                Text("Charge, Effort and Rest are this app's own estimates. They aren't WHOOP's or Zepp's numbers, and they aren't medical advice.")
                Link("Inspired by NOOP", destination: URL(string: "https://github.com/ryanbr/noop")!)
                Link("Protocol work by OpenStrap", destination: URL(string: "https://github.com/sayed0am/unstrap")!)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
