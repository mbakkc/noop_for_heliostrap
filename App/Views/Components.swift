import Charts
import HelioAnalytics
import HelioProtocol
import SwiftUI

/// A scrolling page of cards.
struct Page<Content: View>: View {
    let title: String
    var showsDay = false
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if model.mode == .sample { SampleBanner() }
                    if showsDay { DayPicker() }
                    content
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Theme.background)
            .navigationTitle(title)
            .refreshable { await model.strap.sync() }
            .toolbar { StrapBadge() }
        }
    }
}

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title).font(.headline) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.card, in: .rect(cornerRadius: 16))
    }
}

struct SampleBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Label("Sample data, not yours", systemImage: "eyes").font(.subheadline)
            Spacer()
            Button("Set up strap") { model.leaveSample() }.font(.subheadline.bold())
        }
        .padding(12)
        .background(Theme.card, in: .rect(cornerRadius: 12))
    }
}

struct DayPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let index = model.days.firstIndex { $0.day == model.day?.day }
        HStack {
            step("Previous day", "chevron.left", to: index.map { $0 - 1 })
            Spacer()
            Text(model.day?.day.dayName ?? "Today").font(.headline)
            Spacer()
            step("Next day", "chevron.right", to: index.map { $0 + 1 })
        }
    }

    private func step(_ label: String, _ symbol: String, to index: Int?) -> some View {
        Button {
            guard let index else { return }
            // Back on the last day, follow today again.
            model.selectedDay = index == model.days.count - 1 ? nil : model.days[index].day
        } label: {
            Image(systemName: symbol).frame(width: 44, height: 36)
        }
        .accessibilityLabel(label)
        .disabled(index.map { !model.days.indices.contains($0) } ?? true)
    }
}

/// The strap's state in the corner of every page.
struct StrapBadge: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if model.mode == .strap {
                NavigationLink { StrapView() } label: {
                    HStack(spacing: 4) {
                        if model.strap.isSyncing {
                            ProgressView(value: model.strap.syncProgress).progressViewStyle(.circular)
                            Text("Syncing")
                        } else if let battery = model.strap.battery, model.strap.isReady {
                            Image(systemName: battery.isCharging ? "battery.100percent.bolt" : "battery.75percent")
                            Text("\(battery.level)%")
                        } else {
                            Image(systemName: model.strap.status == .heartRateOnly ? "heart.fill" : "antenna.radiowaves.left.and.right.slash")
                        }
                    }
                    .font(.footnote)
                }
                .accessibilityLabel("Strap: \(model.strap.status.text)")
            }
        }
    }
}

struct ScoreRing: View {
    let name: String
    /// 0–100, or nil without data.
    let score: Double?
    let color: Color
    var caption: String?
    var size: CGFloat = 96

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().stroke(Theme.track, lineWidth: size / 11)
                Circle()
                    .trim(from: 0, to: (score ?? 0) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: size / 11, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(score?.whole ?? "–").font(.system(size: size / 3, weight: .semibold, design: .rounded))
            }
            .frame(width: size, height: size)
            VStack(spacing: 2) {
                Text(name).font(.subheadline.weight(.semibold))
                Text(caption ?? " ").font(.caption).foregroundStyle(Theme.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(score.map { "\($0.whole) of 100\(caption.map { ", \($0)" } ?? "")" } ?? "No data")
    }
}

struct Stat: View {
    let label: String
    let value: String?
    var unit = ""
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "–").font(.title3.weight(.semibold))
                if value != nil, !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(Theme.secondary) }
            }
            if let note { Text(note).font(.caption2).foregroundStyle(Theme.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct StatGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .top), GridItem(.flexible(), alignment: .top)], spacing: 14) { content }
    }
}

/// A name, a bar from 0 to 1 and its value.
struct BarRow: View {
    let label: String
    let share: Double
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(.subheadline).frame(width: 100, alignment: .leading)
            GeometryReader { area in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.track)
                    Capsule().fill(color).frame(width: area.size.width * min(1, max(0, share)))
                }
            }
            .frame(height: 8)
            Text(value).font(.subheadline.monospacedDigit()).frame(width: 84, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Minutes in each heart-rate zone, hardest first.
struct ZoneBars: View {
    let effort: Effort
    let zones: HeartRateZones

    var body: some View {
        let longest = max(1, effort.zoneMinutes.dropFirst().max() ?? 1)
        VStack(spacing: 8) {
            ForEach((1...5).reversed(), id: \.self) { zone in
                BarRow(
                    label: "Zone \(zone) · \(zones.lowerBound(of: zone))+", share: effort.zoneMinutes[zone] / longest,
                    value: duration(effort.zoneMinutes[zone]), color: Theme.zones[zone - 1]
                )
            }
            Text("Zones are shares of your heart-rate reserve, in beats per minute.")
                .font(.caption2).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One signal over time. Touch it to read a value.
struct TimeChart: View {
    private struct Point: Identifiable {
        let time: Date
        let value: Double
        /// Changes at every gap, so the line doesn't bridge missing data.
        let run: Int
        var id: Date { time }
    }

    private let points: [Point]
    private let color: Color
    private let unit: String
    private let height: CGFloat
    @State private var touched: Date?

    /// - Parameter step: readings are averaged over this many seconds.
    init(_ readings: [Reading], step: Int, color: Color, unit: String, height: CGFloat = 160) {
        var points: [Point] = []
        var run = 0
        var i = 0
        while i < readings.count {
            let slot = readings[i].time / step
            var sum = 0.0, count = 0.0
            while i < readings.count, readings[i].time / step == slot {
                sum += readings[i].value
                count += 1
                i += 1
            }
            let time = Date(epoch: slot * step)
            if let last = points.last, time.timeIntervalSince(last.time) > Double(step) * 4 { run += 1 }
            points.append(Point(time: time, value: sum / count, run: run))
        }
        self.points = points
        (self.color, self.unit, self.height) = (color, unit, height)
    }

    /// Under four hours, whole hours would be too few or repeat.
    private var isShort: Bool {
        guard let first = points.first, let last = points.last else { return true }
        return last.time.timeIntervalSince(first.time) < 4 * 3600
    }

    var body: some View {
        let shown = touched.flatMap { touch in points.min { abs($0.time.distance(to: touch)) < abs($1.time.distance(to: touch)) } }
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let shown {
                    Text("\(shown.time.time) · \(shown.value.whole) \(unit)")
                } else if let low = points.map(\.value).min(), let high = points.map(\.value).max() {
                    Text("\(low.whole)–\(high.whole) \(unit)")
                }
            }
            .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondary)
            Chart {
                ForEach(points) {
                    LineMark(x: .value("Time", $0.time), y: .value(unit, $0.value), series: .value("Run", $0.run))
                        .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                if let shown {
                    RuleMark(x: .value("Time", shown.time)).foregroundStyle(Theme.secondary).lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Time", shown.time), y: .value(unit, shown.value)).foregroundStyle(color).symbolSize(70)
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXSelection(value: $touched)
            .quietAxes(isShort ? .dateTime.hour().minute() : .dateTime.hour())
            .frame(height: height)
        }
    }
}

extension View {
    /// - Parameters:
    ///   - format: how the dates along the bottom read.
    ///   - namesRows: for rows with names instead of numbers. The names go beside the plot, clear of the first marks.
    func quietAxes(_ format: Date.FormatStyle, namesRows: Bool = false) -> some View {
        chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { mark in
                AxisValueLabel {
                    // Fixed, or the last label is cut short at the edge of the plot instead of using the space beside it.
                    if let date = mark.as(Date.self) { Text(date, format: format).fixedSize() }
                }
                .foregroundStyle(Theme.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(
                preset: namesRows ? .extended : .automatic, position: namesRows ? .leading : .automatic,
                values: .automatic(desiredCount: 4)
            ) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.track)
                AxisValueLabel().foregroundStyle(Theme.secondary)
            }
        }
    }
}

struct Empty: View {
    let text: String
    let symbol: String

    var body: some View {
        ContentUnavailableView(text, systemImage: symbol).padding(.vertical, 24)
    }
}
