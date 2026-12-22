import SwiftUI

struct IntervalsView: View {
    private struct Phase {
        let name: String
        let end: Date
        let isWork: Bool
        let round: Int
    }

    @Environment(AppModel.self) private var model
    @AppStorage("intervalWork") private var work = 40
    @AppStorage("intervalRest") private var rest = 20
    @AppStorage("intervalRounds") private var rounds = 8
    @State private var phases: [Phase] = []
    @State private var current = 0

    var body: some View {
        VStack(spacing: 24) {
            if phases.indices.contains(current) {
                let phase = phases[current]
                Spacer()
                Text(phase.name).font(.largeTitle.bold())
                TimelineView(.periodic(from: .now, by: 0.2)) { context in
                    Text(clock(Int(phase.end.timeIntervalSince(context.date).rounded(.up))))
                        .font(.system(size: 104, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                Text(phase.round == 0 ? "\(rounds) rounds" : "Round \(phase.round) of \(rounds)").foregroundStyle(Theme.secondary)
                if let bpm = model.strap.heartRate { Label("\(bpm) bpm", systemImage: "heart.fill") }
                Spacer()
                Button("Stop") { phases = [] }.buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Card {
                    Stepper("Work: \(clock(work))", value: $work, in: 5...600, step: 5)
                    Stepper("Rest: \(clock(rest))", value: $rest, in: 0...600, step: 5)
                    Stepper("Rounds: \(rounds)", value: $rounds, in: 1...50)
                }
                Text("Takes \(clock(rounds * work + (rounds - 1) * rest)), after a 5-second start.").foregroundStyle(Theme.secondary)
                Button("Start") { start() }.buttonStyle(.borderedProminent).controlSize(.large)
                Text("The strap buzzes long for work, twice for rest and three times at the end. Keep the app open: iOS pauses timers in the background.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
                Spacer()
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Theme.background)
        .navigationTitle("Intervals")
        .navigationBarTitleDisplayMode(.inline)
        .streamsHeartRate()
        .sensoryFeedback(.impact(weight: .heavy), trigger: current)
        .task(id: phases.first?.end) { await run() }
    }

    private func start() {
        var at = Date().addingTimeInterval(5)
        var phases = [Phase(name: "Get ready", end: at, isWork: false, round: 0)]
        for round in 1...rounds {
            at += Double(work)
            phases.append(Phase(name: "Work", end: at, isWork: true, round: round))
            if rest > 0, round < rounds {
                at += Double(rest)
                phases.append(Phase(name: "Rest", end: at, isWork: false, round: round))
            }
        }
        current = 0
        self.phases = phases
    }

    private func run() async {
        // Ends are fixed times, so late wake-ups don't add up.
        for (i, phase) in phases.enumerated() where phase.end > Date() {
            current = i
            if i > 0 { model.strap.buzz(phase.isWork ? [600] : [150, 150, 150]) }
            do { try await Task.sleep(for: .seconds(max(0, phase.end.timeIntervalSinceNow))) } catch { return }
        }
        if !phases.isEmpty {
            model.strap.buzz([200, 150, 200, 150, 200])
            phases = []
        }
    }
}
