import SwiftUI

struct BreatheView: View {
    private struct Pattern: Identifiable, Hashable {
        let name: String
        let about: String
        /// Seconds to breathe in, hold, breathe out, hold.
        let steps: [Double]
        var id: String { name }
    }

    private static let patterns = [
        Pattern(name: "Slow", about: "5.5 seconds in, 5.5 out", steps: [5.5, 0, 5.5, 0]),
        Pattern(name: "Box", about: "4 in, 4 hold, 4 out, 4 hold", steps: [4, 4, 4, 4]),
        Pattern(name: "4-7-8", about: "4 in, 7 hold, 8 out", steps: [4, 7, 8, 0]),
    ]

    @Environment(AppModel.self) private var model
    @State private var pattern = Self.patterns[0]
    @State private var minutes = 3
    @State private var end: Date?
    @State private var step = 0
    @State private var isFull = false
    @State private var firstHeartRate: Int?

    var body: some View {
        VStack(spacing: 28) {
            Picker("Pattern", selection: $pattern) { ForEach(Self.patterns) { Text($0.name).tag($0) } }
                .pickerStyle(.segmented).disabled(end != nil)
            Text(pattern.about).font(.subheadline).foregroundStyle(Theme.secondary)
            Spacer()
            ZStack {
                Circle().stroke(Theme.track, lineWidth: 2)
                Circle().fill(Theme.blue.opacity(0.35)).scaleEffect(isFull ? 1 : 0.35)
                Text(end == nil ? "Ready" : ["Breathe in", "Hold", "Breathe out", "Hold"][step]).font(.title2.weight(.semibold))
            }
            .frame(width: 260, height: 260)
            Spacer()
            HStack {
                Stat(label: "Heart rate", value: model.strap.heartRate.map(String.init), unit: "bpm", note: change)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Stat(label: "Left", value: clock(end.map { Int($0.timeIntervalSince(context.date).rounded(.up)) } ?? minutes * 60))
                }
            }
            if end == nil {
                Stepper("\(minutes) minutes", value: $minutes, in: 1...20)
            }
            Button(end == nil ? "Start" : "Stop") { end = end == nil ? Date().addingTimeInterval(Double(minutes) * 60) : nil }
                .buttonStyle(.borderedProminent).controlSize(.large)
            Text(model.strap.isReady ? "The strap buzzes once to breathe in and twice to breathe out." : "Connect your strap and it will buzz the rhythm.")
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Theme.background)
        .navigationTitle("Breathe")
        .navigationBarTitleDisplayMode(.inline)
        .streamsHeartRate()
        .sensoryFeedback(.impact, trigger: step) { _, _ in end != nil }
        .task(id: end) { await run() }
    }

    private var change: String? {
        guard end != nil, let first = firstHeartRate, let now = model.strap.heartRate, now != first else { return nil }
        return "\(now > first ? "+" : "−")\(abs(now - first)) since the start"
    }

    private func run() async {
        guard let end else {
            withAnimation(.easeOut(duration: 0.5)) { isFull = false }
            return
        }
        firstHeartRate = model.strap.heartRate
        // Finishes the breath it's in.
        while !Task.isCancelled, Date() < end {
            for (i, seconds) in pattern.steps.enumerated() where seconds > 0 && !Task.isCancelled {
                step = i
                switch i {
                case 0:
                    model.strap.buzz([120])
                    withAnimation(.easeInOut(duration: seconds)) { isFull = true }
                case 2:
                    model.strap.buzz([80, 120, 80])
                    withAnimation(.easeInOut(duration: seconds)) { isFull = false }
                default: break
                }
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
        if !Task.isCancelled { self.end = nil }
    }
}
