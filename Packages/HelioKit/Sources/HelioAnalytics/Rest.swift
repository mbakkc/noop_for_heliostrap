import Foundation
import HelioProtocol

/// One main sleep and the body signals recorded during it.
public struct Night: Equatable, Sendable {
    public let segments: [SleepSegment]
    public let strapScore: Int?
    /// Mean RMSSD in ms.
    public let hrv: Double?
    /// The lowest half-hour average, or the strap's own resting heart rate without minute data.
    public let restingHeartRate: Double?
    public let averageHeartRate: Double?
    public let respiration: Double?
    public let skinTemperature: Double?
    public let spO2: Double?

    public init(sleep: SleepRecord, minutes: [ActivityMinute], readings: NightReadings) {
        segments = sleep.main
        strapScore = sleep.strapScore
        let range = (sleep.main.first?.start ?? 0)..<max(sleep.main.first?.start ?? 0, sleep.main.last?.end ?? 0)
        func mean(_ readings: [Reading], atLeast count: Int, in values: ClosedRange<Double>) -> Double? {
            let kept = readings.filter { range.contains($0.time) && values.contains($0.value) }.map(\.value)
            return kept.count >= count ? kept.mean : nil
        }
        hrv = mean(readings.rmssd, atLeast: 3, in: 5...200)
        respiration = mean(readings.respiration, atLeast: 1, in: 4...40)
        skinTemperature = mean(readings.skinTemperature, atLeast: 30, in: 20...42)
        spO2 = mean(readings.spO2, atLeast: 5, in: 80...100)
        let asleep = minutes.filter { range.contains($0.time) }
        averageHeartRate = asleep.compactMap { $0.heartRate.map(Double.init) }.mean
        restingHeartRate = Self.lowestHalfHour(asleep) ?? readings.strapRestingHeartRate
    }

    static func lowestHalfHour(_ minutes: [ActivityMinute]) -> Double? {
        let points = minutes.compactMap { m in m.heartRate.map { (m.time, Double($0)) } }
        var lowest: Double?
        var first = 0
        var sum = 0.0
        for (i, point) in points.enumerated() {
            sum += point.1
            while points[first].0 <= point.0 - 30 * 60 {
                sum -= points[first].1
                first += 1
            }
            let count = i - first + 1
            if count >= 20 { lowest = min(lowest ?? .infinity, sum / Double(count)) }
        }
        return lowest
    }

    public var start: Int { segments.first?.start ?? 0 }
    public var end: Int { segments.last?.end ?? 0 }

    public func minutes(of kind: StageKind) -> Double {
        segments.reduce(0) { $1.kind == kind ? $0 + Double($1.end - $1.start) / 60 : $0 }
    }

    public var minutesInBed: Double { Double(end - start) / 60 }
    public var minutesAsleep: Double { minutes(of: .light) + minutes(of: .deep) + minutes(of: .rem) }
    public var efficiency: Double { minutesInBed > 0 ? min(1, minutesAsleep / minutesInBed) : 0 }
    /// Deep and REM as a share of sleep.
    public var restorativeShare: Double {
        minutesAsleep > 0 ? (minutes(of: .deep) + minutes(of: .rem)) / minutesAsleep : 0
    }
}

public struct NightReadings: Equatable, Sendable {
    public var rmssd: [Reading] = []
    public var respiration: [Reading] = []
    public var skinTemperature: [Reading] = []
    public var spO2: [Reading] = []
    public var strapRestingHeartRate: Double?

    public init() {}
}

/// One part of a score, so the app can show its working.
public struct ScorePart: Equatable, Identifiable, Sendable {
    public let name: String
    /// 0–100.
    public let score: Double
    public let weight: Double
    public var id: String { name }
}

/// How good a night was, 0–100. The weights are this app's choice, not a published model.
public struct Rest: Equatable, Sendable {
    public let score: Double
    public let parts: [ScorePart]

    /// - Parameter earlierBedtimes: the previous nights' bedtimes in minutes from midnight (−30 is 23:30).
    public init?(night: Night, needMinutes: Double, bedtime: Double, earlierBedtimes: [Double]) {
        guard night.minutesAsleep > 0, needMinutes > 0 else { return nil }
        func scaled(_ value: Double, from low: Double, to high: Double) -> Double {
            100 * min(1, max(0, (value - low) / (high - low)))
        }
        var parts = [
            ScorePart(name: "Duration", score: scaled(night.minutesAsleep / needMinutes, from: 0, to: 1), weight: 0.5),
            ScorePart(name: "Efficiency", score: scaled(night.efficiency, from: 0.6, to: 0.92), weight: 0.2),
            ScorePart(name: "Deep & REM", score: scaled(night.restorativeShare, from: 0, to: 0.4), weight: 0.2),
        ]
        if earlierBedtimes.count >= 3, let usual = Array(earlierBedtimes.suffix(14)).median {
            // Half an hour either way is nothing; three hours is a different schedule.
            parts.append(ScorePart(name: "Regularity", score: 100 - scaled(abs(bedtime - usual), from: 30, to: 180), weight: 0.1))
        }
        self.parts = parts
        score = parts.reduce(0) { $0 + $1.score * $1.weight } / parts.reduce(0) { $0 + $1.weight }
    }
}

public enum SleepNeed {
    /// The last week's shortfall in minutes. Sleeping longer than the goal pays some back.
    public static func debt(asleep: [Double], goal: Double) -> Double {
        asleep.suffix(7).reduce(0) { max(0, $0 + goal - $1) }
    }

    /// Tonight: the goal, a quarter of the debt (an hour at most), and up to half an hour for a hard day.
    public static func tonight(goal: Double, debt: Double, effort: Double) -> Double {
        goal + min(60, debt / 4) + 30 * min(1, max(0, (effort - 40) / 40))
    }
}
