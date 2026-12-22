import HelioAnalytics
import HelioProtocol
import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: "HelioNoop", showsDay: true) {
            StrapNotice()
            if let day = model.day {
                rings(day)
                insight(day)
                activity(day)
                if let charge = day.charge { ChargeCard(charge: charge) }
                StressCard(day: day)
                ForEach(model.dayWorkouts, id: \.start) { WorkoutRow(workout: $0) }
            } else if model.isLoading {
                ProgressView().padding(.top, 80)
            } else {
                Empty(text: "Nothing recorded yet", symbol: "circle.dashed")
            }
            LiveCard()
        }
    }

    private func rings(_ day: DaySummary) -> some View {
        Card {
            HStack(alignment: .top) {
                Spacer(minLength: 0)
                ScoreRing(name: "Charge", score: day.charge?.score, color: day.charge?.band.color ?? Theme.track, caption: day.charge?.band.label)
                Spacer(minLength: 0)
                ScoreRing(name: "Effort", score: day.effort?.score, color: Theme.blue, caption: day.charge.map {
                    "Aim \($0.suggestedEffort.lowerBound.whole)–\($0.suggestedEffort.upperBound.whole)"
                })
                Spacer(minLength: 0)
                ScoreRing(name: "Rest", score: day.rest?.score, color: Theme.violet, caption: day.night.map { duration($0.minutesAsleep) })
                Spacer(minLength: 0)
            }
        }
    }

    private func insight(_ day: DaySummary) -> some View {
        let insight = Insight(day)
        return Card(insight.headline) {
            ForEach(insight.reasons, id: \.self) {
                Label($0, systemImage: "circle.fill").font(.subheadline).foregroundStyle(Theme.secondary)
                    .labelStyle(BulletStyle())
            }
        }
    }

    private func activity(_ day: DaySummary) -> some View {
        // The strap's own count is ahead of the synced minutes, but only knows about today.
        let isToday = Calendar.current.isDateInToday(day.day)
        let steps = max(day.steps, isToday ? model.strap.steps?.steps ?? 0 : 0)
        return Card("Activity") {
            StatGrid {
                Stat(label: "Steps", value: steps.formatted(), note: "of \(model.profile.stepGoal.formatted())")
                Stat(label: "Resting heart rate", value: day.night?.restingHeartRate?.whole, unit: "bpm")
                Stat(label: "HRV", value: day.night?.hrv?.whole, unit: "ms")
                Stat(label: "Tonight's sleep need", value: duration(day.sleepNeed))
            }
        }
    }
}

private struct BulletStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.imageScale(.small).font(.system(size: 6))
            configuration.title
        }
    }
}

/// Why nothing new is coming in, when that's so.
struct StrapNotice: View {
    @Environment(AppModel.self) private var model

    private var message: (String, String)? {
        guard model.mode == .strap else { return nil }
        switch model.strap.status {
        case .bluetoothDenied:
            return ("Bluetooth isn't allowed", "Allow it in Settings › Privacy & Security › Bluetooth.")
        case .bluetoothOff: return ("Bluetooth is off", "Turn it on to reach your strap.")
        case .failed(let reason): return ("The strap turned us down", reason)
        case .heartRateOnly:
            return ("Heart rate only", "Add your auth key to get sleep, HRV, steps and history.")
        default:
            return model.strap.syncProblem.map { ("Sync problem", $0) }
        }
    }

    var body: some View {
        if let (title, text) = message {
            NavigationLink { StrapView() } label: {
                Card {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(title, systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold())
                            Text(text).font(.footnote).foregroundStyle(Theme.secondary).multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}

struct ChargeCard: View {
    let charge: Charge

    var body: some View {
        Card("What moved your Charge") {
            ForEach(charge.drivers) { driver in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(driver.signal)).font(.subheadline)
                        if let usual = driver.usual {
                            Text("Usually \(text(usual, driver.signal))").font(.caption).foregroundStyle(Theme.secondary)
                        }
                    }
                    Spacer()
                    Text(text(driver.value, driver.signal)).font(.subheadline.monospacedDigit())
                    Image(systemName: symbol(driver.effect)).foregroundStyle(Theme.secondary).frame(width: 24)
                        .accessibilityLabel(driver.effect > 0.5 ? "helped" : driver.effect < -0.5 ? "held you back" : "about normal")
                }
            }
            Text("Arrows show what helped or held back your recovery, compared with your last 28 nights.")
                .font(.caption2).foregroundStyle(Theme.secondary)
        }
    }

    private func symbol(_ effect: Double) -> String { effect > 0.5 ? "arrow.up" : effect < -0.5 ? "arrow.down" : "equal" }

    private func name(_ signal: Charge.Driver.Signal) -> String {
        switch signal {
        case .hrv: "Heart-rate variability"
        case .restingHeartRate: "Resting heart rate"
        case .sleep: "Rest score"
        case .respiration: "Breathing rate"
        case .skinTemperature: "Skin temperature"
        }
    }

    private func text(_ value: Double, _ signal: Charge.Driver.Signal) -> String {
        switch signal {
        case .hrv: "\(value.whole) ms"
        case .restingHeartRate: "\(value.whole) bpm"
        case .sleep: value.whole
        case .respiration: "\(value.tenth) /min"
        case .skinTemperature: "\(value.tenth) °C"
        }
    }
}

struct StressCard: View {
    let day: DaySummary
    @Environment(AppModel.self) private var model
    @State private var readings: [Reading] = []

    var body: some View {
        Group {
            if let average = day.stress {
                Card("Stress") {
                    TimeChart(readings, step: 900, color: Theme.blue, unit: "of 100", height: 120)
                    Text("Average \(average.whole). Measured by the strap; higher means more strained.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }
        }
        .task(id: day) { readings = await model.readings(.stress, on: day) }
    }
}

struct LiveCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationLink { LiveView() } label: {
            Card {
                HStack {
                    Label("Live heart rate", systemImage: "heart.fill").font(.subheadline.weight(.semibold))
                    Spacer()
                    if let bpm = model.strap.heartRate { Text("\(bpm) bpm").font(.subheadline.monospacedDigit()) }
                    Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}
