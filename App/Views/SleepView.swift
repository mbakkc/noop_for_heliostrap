import Charts
import HelioAnalytics
import HelioProtocol
import SwiftUI

struct SleepView: View {
    @Environment(AppModel.self) private var model
    @State private var minutes: [ActivityMinute] = []

    var body: some View {
        Page(title: "Rest", showsDay: true) {
            if let day = model.day, let night = day.night {
                Card {
                    HStack(spacing: 20) {
                        ScoreRing(name: "Rest", score: day.rest?.score, color: Theme.violet, size: 110)
                        VStack(alignment: .leading, spacing: 10) {
                            Stat(label: "Asleep", value: duration(night.minutesAsleep))
                            Stat(label: "In bed", value: "\(Date(epoch: night.start).time) – \(Date(epoch: night.end).time)")
                        }
                    }
                }
                Card("Stages") {
                    Hypnogram(night: night)
                    ForEach(StageKind.ordered, id: \.self) { kind in
                        BarRow(
                            label: kind.label, share: night.minutes(of: kind) / max(1, night.minutesInBed),
                            value: duration(night.minutes(of: kind)), color: kind.color
                        )
                    }
                }
                Card("During the night") {
                    StatGrid {
                        Stat(label: "HRV", value: night.hrv?.whole, unit: "ms")
                        Stat(label: "Resting heart rate", value: night.restingHeartRate?.whole, unit: "bpm")
                        Stat(label: "Breathing", value: night.respiration?.tenth, unit: "/min")
                        Stat(label: "Skin temperature", value: night.skinTemperature?.tenth, unit: "°C")
                        Stat(label: "Blood oxygen", value: night.spO2?.whole, unit: "%")
                        Stat(label: "Efficiency", value: (night.efficiency * 100).whole, unit: "%")
                    }
                    let rates = minutes.compactMap { m in m.heartRate.map { Reading(time: m.time, value: Double($0)) } }
                    if rates.count > 10 { TimeChart(rates, step: 300, color: Theme.red, unit: "bpm") }
                }
                if let rest = day.rest {
                    Card("How Rest adds up") {
                        ForEach(rest.parts) {
                            BarRow(label: $0.name, share: $0.score / 100, value: $0.score.whole, color: Theme.violet)
                        }
                        Text("Duration counts for half. This is the app's own formula, not Zepp's sleep score\(night.strapScore.map { " (\($0))" } ?? "").")
                            .font(.caption).foregroundStyle(Theme.secondary)
                    }
                }
                Card("Sleep debt") {
                    StatGrid {
                        Stat(label: "Owed from the last week", value: duration(day.sleepDebt))
                        Stat(label: "Need tonight", value: duration(day.sleepNeed))
                        if day.napMinutes > 0 { Stat(label: "Naps", value: duration(day.napMinutes)) }
                    }
                }
            } else {
                Empty(text: "No sleep recorded for this day", symbol: "moon.zzz")
            }
        }
        .task(id: model.day) {
            guard let night = model.day?.night else { return }
            minutes = await model.minutes(from: night.start, to: night.end)
        }
    }
}

private struct Hypnogram: View {
    let night: Night
    @State private var touched: Date?

    var body: some View {
        let shown = touched.flatMap { touch in
            night.segments.first { Date(epoch: $0.start) <= touch && touch < Date(epoch: $0.end) }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text(shown.map { "\($0.kind.label) · \(Date(epoch: $0.start).time) – \(Date(epoch: $0.end).time)" } ?? "Touch to read a stage")
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Chart(night.segments, id: \.start) { segment in
                RectangleMark(
                    xStart: .value("From", Date(epoch: segment.start)), xEnd: .value("To", Date(epoch: segment.end)),
                    y: .value("Stage", segment.kind.label), height: .fixed(18)
                )
                .foregroundStyle(segment.kind.color)
                .cornerRadius(3)
                .opacity(shown == nil || shown == segment ? 1 : 0.4)
            }
            .chartYScale(domain: StageKind.ordered.map(\.label))
            .chartXSelection(value: $touched)
            .quietAxes(.dateTime.hour())
            // Beside the plot: inside it, the names would lie on top of the first stages.
            .chartYAxis {
                AxisMarks(preset: .extended, position: .leading) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.track)
                    AxisValueLabel().foregroundStyle(Theme.secondary)
                }
            }
            .frame(height: 150)
        }
    }
}
