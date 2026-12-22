import HelioAnalytics
import HelioProtocol
import SwiftUI

struct EffortView: View {
    @Environment(AppModel.self) private var model
    @State private var minutes: [ActivityMinute] = []

    var body: some View {
        Page(title: "Effort", showsDay: true) {
            if let day = model.day, let effort = day.effort {
                Card {
                    HStack(spacing: 20) {
                        ScoreRing(name: "Effort", score: effort.score, color: Theme.blue, size: 110)
                        VStack(alignment: .leading, spacing: 10) {
                            if let aim = day.charge?.suggestedEffort {
                                Stat(label: "Suits today's Charge", value: "\(aim.lowerBound.whole)–\(aim.upperBound.whole)")
                            }
                            Stat(label: "Highest heart rate", value: day.maxHeartRate.map(String.init), unit: "bpm")
                        }
                    }
                }
                let rates = minutes.compactMap { m in m.heartRate.map { Reading(time: m.time, value: Double($0)) } }
                if !rates.isEmpty {
                    Card("Heart rate") { TimeChart(rates, step: 300, color: Theme.red, unit: "bpm") }
                }
                Card("Time in zones") { ZoneBars(effort: effort, zones: day.zones) }
                Card("Training load: \(day.trainingLoad.state.label)") {
                    Text(day.trainingLoad.state.explanation).font(.subheadline).foregroundStyle(Theme.secondary)
                    StatGrid {
                        Stat(label: "Daily average, 7 days", value: day.trainingLoad.acute.whole)
                        Stat(label: "Daily average, 28 days", value: day.trainingLoad.chronic.whole)
                    }
                }
            } else {
                Empty(text: "No heart rate for this day", symbol: "flame")
            }
            if !model.workouts.isEmpty {
                Text("Workouts").font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                LazyVStack(spacing: 12) {
                    ForEach(model.workouts, id: \.start) { WorkoutRow(workout: $0) }
                }
            }
        }
        .task(id: model.day) {
            guard let day = model.day else { return }
            let from = Int(day.day.timeIntervalSince1970)
            minutes = await model.minutes(from: from, to: from + 86_400)
        }
    }
}

struct WorkoutRow: View {
    let workout: WorkoutRecord

    var body: some View {
        NavigationLink { WorkoutView(workout: workout) } label: {
            Card {
                HStack(spacing: 14) {
                    Image(systemName: workout.symbol).font(.title2).foregroundStyle(Theme.blue).frame(width: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(workout.name).font(.subheadline.weight(.semibold))
                        Text("\(Date(epoch: workout.start).dayName), \(Date(epoch: workout.start).time)")
                            .font(.caption).foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    Text(clock(workout.duration)).font(.subheadline.monospacedDigit())
                    Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct WorkoutView: View {
    let workout: WorkoutRecord
    @Environment(AppModel.self) private var model

    var body: some View {
        let zones = model.zones(at: workout.start)
        let effort = Effort(readings: workout.heartRate, zones: zones)
        ScrollView {
            VStack(spacing: 12) {
                Card(Date(epoch: workout.start).formatted(date: .complete, time: .shortened)) {
                    StatGrid {
                        Stat(label: "Duration", value: clock(workout.duration))
                        if !workout.heartRate.isEmpty { Stat(label: "Effort", value: effort.score.whole) }
                        Stat(label: "Average heart rate", value: workout.averageHeartRate.map(String.init), unit: "bpm")
                        Stat(label: "Highest heart rate", value: workout.maxHeartRate.map(String.init), unit: "bpm")
                        Stat(label: "Energy", value: workout.calories.map(String.init), unit: "kcal")
                        if let load = workout.strapLoad { Stat(label: "Load from the strap", value: "\(load)") }
                    }
                }
                if workout.heartRate.isEmpty {
                    Empty(text: "The strap has no heart-rate curve for this workout", symbol: "waveform.path.ecg")
                } else {
                    Card("Heart rate") { TimeChart(workout.heartRate, step: 15, color: Theme.red, unit: "bpm", height: 200) }
                    Card("Time in zones") { ZoneBars(effort: effort, zones: zones) }
                }
            }
            .padding()
        }
        .background(Theme.background)
        .navigationTitle(workout.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
