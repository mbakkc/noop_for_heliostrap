import Foundation
import HelioProtocol

/// A made-up month, for looking around without a strap. The app keeps it in a database of its own.
public enum SampleData {
    /// Small, repeatable pseudo-random numbers (SplitMix64), so the sample always looks the same.
    private struct Dice {
        var state: UInt64
        mutating func roll() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        /// Roughly normal, mostly within ±1.
        mutating func wobble() -> Double { (roll() + roll() + roll() - 1.5) / 0.75 }
    }

    /// Heart rate during the 42-minute sample workout.
    private static func training(_ resting: Double, _ push: Double, second: Int) -> Double {
        let progress = Double(second) / (42 * 60)
        return resting + push + 22 * sin(progress * 9) + 14 * progress
    }

    public static func fill(_ store: Store, now: Date = Date(), days: Int = 35, calendar: Calendar = .current) async throws {
        var dice = Dice(state: 7)
        let today = calendar.startOfDay(for: now)
        let limit = Int(now.timeIntervalSince1970)
        for ago in (0..<days).reversed() {
            guard let date = calendar.date(byAdding: .day, value: -ago, to: today) else { continue }
            let midnight = Int(date.timeIntervalSince1970)
            // Two weeks of ordinary life, with a rough patch about ten days ago.
            let strain = (8...10).contains(ago) ? 1.0 : 0.0
            let form = dice.wobble() * 0.5 - strain * 1.6
            let bedtime = midnight - 45 * 60 + Int(dice.wobble() * 35 + strain * 50) * 60
            let resting = 53 - form * 2.2

            // Night: 90-minute cycles, deep sleep early and REM late.
            var segments: [SleepSegment] = []
            var at = bedtime
            let cycles = strain > 0 || dice.roll() < 0.45 ? 4 : 5
            let restlessness = 6 + dice.roll() * 14 + strain * 10
            for cycle in 0..<cycles {
                let late = Double(cycle)
                let deep: Double = max(4, 34 - late * 9 + dice.roll() * 8)
                let rem: Double = 9 + late * 7 + dice.roll() * 6
                let awake: Double = dice.roll() * restlessness
                let parts: [(StageKind, Double)] = [
                    (.light, 34 + dice.roll() * 12), (.deep, deep), (.light, 14 + dice.roll() * 8), (.rem, rem), (.awake, awake),
                ]
                for (kind, minutes) in parts where minutes >= 1 {
                    let end = at + Int(minutes) * 60
                    segments.append(SleepSegment(start: at, end: end, kind: kind))
                    at = end
                }
            }
            let wake = at
            if wake <= limit {
                try await store.save(
                    .sleep([SleepRecord(day: midnight, main: segments, strapScore: Int(80 + form * 6))]), type: .sleep, next: nil
                )
                let times = Array(stride(from: bedtime + 300, to: wake, by: 300))
                try await store.save(.readings(times.map {
                    Reading(time: $0, value: (58 * exp(form * 0.14 + dice.wobble() * 0.12)).rounded())
                }), type: .rmssd, next: nil)
                try await store.save(.readings(times.map { Reading(time: $0, value: (15 - form * 0.4 + dice.wobble() * 0.5).rounded()) }), type: .respiration, next: nil)
                try await store.save(.readings(times.map { Reading(time: $0, value: min(100, (96.5 + dice.wobble()).rounded())) }), type: .sleepSpO2, next: nil)
                try await store.save(.readings(stride(from: bedtime, to: wake, by: 60).map {
                    Reading(time: $0, value: 34.1 + strain * 0.5 + dice.wobble() * 0.15)
                }), type: .skinTemperature, next: nil)
            }

            // Day: a commute, a lunch walk, and a workout most days.
            let trains = ago % 7 != 1 && ago % 3 != 2
            let workout = midnight + 17 * 3600 + 1800
            let push = 58 + dice.roll() * 26
            var minutes: [ActivityMinute] = []
            var stress: [Reading] = []
            for time in stride(from: bedtime, to: min(midnight + 23 * 3600 + 15 * 60, limit), by: 60) {
                let hour = Double(time - midnight) / 3600
                let isAsleep = time < wake
                let isTraining = trains && time >= workout && time < workout + 42 * 60
                let isWalking = !isAsleep && [8.2, 12.6, 18.9].contains { hour >= $0 && hour < $0 + 0.33 }
                var bpm = resting + (isAsleep ? 3 + 2 * cos(hour) : 22 + 5 * sin(hour * 1.3))
                var steps = !isAsleep && dice.roll() < 0.18 ? Int(dice.roll() * 30) : 0
                if isWalking { (bpm, steps) = (resting + 48, 95 + Int(dice.roll() * 15)) }
                if isTraining {
                    (bpm, steps) = (training(resting, push, second: time - workout), 150)
                }
                minutes.append(ActivityMinute(
                    time: time, isWorn: true, intensity: steps, steps: steps, heartRate: Int(bpm + dice.wobble() * 2.5)
                ))
                if !isAsleep, !isTraining, time % 300 == 0 {
                    let value: Double = 34 + 14 * sin(hour * 0.9) + dice.wobble() * 9 + strain * 14
                    stress.append(Reading(time: time, value: min(95, max(8, value)).rounded()))
                }
            }
            try await store.save(.activity(minutes), type: .activity, next: nil)
            try await store.save(.readings(stress), type: .stress, next: nil)
            if trains, workout + 42 * 60 <= limit {
                let heart = stride(from: 0, to: 42 * 60, by: 5).map {
                    Reading(time: workout + $0, value: training(resting, push, second: $0).rounded())
                }
                let rates = heart.map { Int($0.value) }
                try await store.save(.workout(WorkoutRecord(
                    start: workout, sportCode: 1, duration: 42 * 60, calories: 410,
                    averageHeartRate: rates.reduce(0, +) / rates.count, maxHeartRate: rates.max(), heartRate: heart
                )), type: .workout, next: nil)
            }
        }
    }
}
