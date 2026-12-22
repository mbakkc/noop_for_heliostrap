import Charts
import HelioAnalytics
import SwiftUI

struct TrendsView: View {
    enum Metric: String, CaseIterable, Identifiable {
        case charge = "Charge", rest = "Rest", effort = "Effort", hrv = "HRV", resting = "Resting heart rate"
        case asleep = "Time asleep", steps = "Steps", respiration = "Breathing rate", temperature = "Skin temperature"
        case oxygen = "Blood oxygen", stress = "Stress"

        var id: Self { self }

        func value(_ day: DaySummary) -> Double? {
            switch self {
            case .charge: day.charge?.score
            case .rest: day.rest?.score
            case .effort: day.effort?.score
            case .hrv: day.night?.hrv
            case .resting: day.night?.restingHeartRate
            case .asleep: day.night.map { $0.minutesAsleep / 60 }
            // A day the strap wasn't worn isn't a day without steps.
            case .steps: day.effort == nil ? nil : Double(day.steps)
            case .respiration: day.night?.respiration
            case .temperature: day.night?.skinTemperature
            case .oxygen: day.night?.spO2
            case .stress: day.stress
            }
        }

        func text(_ value: Double) -> String {
            switch self {
            case .charge, .rest, .effort, .steps, .stress: value.whole
            case .hrv: "\(value.whole) ms"
            case .resting: "\(value.whole) bpm"
            case .asleep: duration(value * 60)
            case .respiration: "\(value.tenth) /min"
            case .temperature: "\(value.tenth) °C"
            case .oxygen: "\(value.whole) %"
            }
        }

        /// Totals and scores start at zero; body signals are about small changes.
        var isBar: Bool { [.charge, .rest, .effort, .asleep, .steps].contains(self) }
    }

    @Environment(AppModel.self) private var model
    @State private var metric = Metric.charge
    @State private var span = 30
    @State private var touched: Date?

    var body: some View {
        Page(title: "Trends") {
            HStack {
                Picker("Measure", selection: $metric) { ForEach(Metric.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.menu)
                Spacer()
                Picker("Days", selection: $span) { ForEach([14, 30, 90], id: \.self) { Text("\($0) d").tag($0) } }
                    .pickerStyle(.segmented).frame(width: 170)
            }
            let days = model.days.suffix(span).map { (day: $0.day, value: metric.value($0)) }
            let points = days.compactMap { day in day.value.map { Point(day: day.day, value: $0) } }
            if points.isEmpty {
                Empty(text: "No data for this yet", symbol: "chart.xyaxis.line")
            } else {
                chart(points)
                Card("Every day") {
                    ForEach(points.reversed()) { point in
                        HStack {
                            Text(point.day.dayName).foregroundStyle(Theme.secondary)
                            Spacer()
                            Text(metric.text(point.value)).monospacedDigit()
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
    }

    private struct Point: Identifiable {
        let day: Date
        let value: Double
        var id: Date { day }
    }

    private func chart(_ points: [Point]) -> some View {
        let average = points.reduce(0) { $0 + $1.value } / Double(points.count)
        let shown = touched.flatMap { touch in points.first { Calendar.current.isDate($0.day, inSameDayAs: touch) } }
        return Card(metric.rawValue) {
            Text(shown.map { "\($0.day.dayName) · \(metric.text($0.value))" } ?? "Average \(metric.text(average))")
                .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondary)
            Chart {
                ForEach(points) { point in
                    if metric.isBar {
                        BarMark(x: .value("Day", point.day, unit: .day), y: .value(metric.rawValue, point.value), width: .ratio(0.7))
                            .foregroundStyle(Theme.blue).cornerRadius(3)
                            .opacity(shown == nil || shown?.day == point.day ? 1 : 0.4)
                    } else {
                        LineMark(x: .value("Day", point.day, unit: .day), y: .value(metric.rawValue, point.value))
                            .foregroundStyle(Theme.blue).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        if shown?.day == point.day {
                            PointMark(x: .value("Day", point.day, unit: .day), y: .value(metric.rawValue, point.value))
                                .foregroundStyle(Theme.blue).symbolSize(70)
                        }
                    }
                }
                RuleMark(y: .value("Average", average))
                    .foregroundStyle(Theme.secondary).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
            .chartYScale(domain: .automatic(includesZero: metric.isBar))
            .chartXSelection(value: $touched)
            .quietAxes(.dateTime.month(.abbreviated).day())
            .frame(height: 220)
            Text("The dashed line is the average.").font(.caption2).foregroundStyle(Theme.secondary)
        }
    }
}
