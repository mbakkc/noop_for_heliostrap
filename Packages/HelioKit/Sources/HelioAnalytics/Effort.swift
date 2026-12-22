import Foundation
import HelioProtocol

/// What the scores need to know about the wearer. Stays on the phone.
public struct Profile: Equatable, Codable, Sendable {
    public var birthYear: Int
    /// Set when you know your real maximum; otherwise it's estimated from age.
    public var measuredMaxHeartRate: Int?
    public var sleepGoalHours: Double
    public var stepGoal: Int

    public init(birthYear: Int = 1990, measuredMaxHeartRate: Int? = nil, sleepGoalHours: Double = 8, stepGoal: Int = 8000) {
        self.birthYear = birthYear
        self.measuredMaxHeartRate = measuredMaxHeartRate
        self.sleepGoalHours = sleepGoalHours
        self.stepGoal = stepGoal
    }

    /// Tanaka, Monahan & Seals 2001: 208 − 0.7 × age.
    public func maxHeartRate(inYear year: Int) -> Double {
        if let measuredMaxHeartRate { return Double(measuredMaxHeartRate) }
        return 208 - 0.7 * Double(min(max(year - birthYear, 10), 100))
    }
}

/// Heart-rate zones as shares of heart-rate reserve (Karvonen 1957): 50, 60, 70, 80 and 90 %.
public struct HeartRateZones: Equatable, Sendable {
    public let resting: Double
    public let maximum: Double

    public init(resting: Double, maximum: Double) {
        self.resting = resting
        self.maximum = max(maximum, resting + 30)
    }

    /// 0 below zone 1, up to 5.
    public func zone(_ bpm: Double) -> Int {
        let share = (bpm - resting) / (maximum - resting)
        return min(5, max(0, Int((share * 10 + 1e-9).rounded(.down)) - 4))
    }

    /// The lowest heart rate in a zone from 1 to 5.
    public func lowerBound(of zone: Int) -> Int {
        Int((resting + (maximum - resting) * (0.4 + 0.1 * Double(zone))).rounded(.up))
    }
}

/// Cardiovascular load: minutes in each zone weighted 1 to 5 (after Edwards 1993, on heart-rate reserve),
/// shown on a 0–100 logarithmic scale where 100 would be a whole day in zone 5.
public struct Effort: Equatable, Sendable {
    /// Minutes in zones 0 to 5.
    public private(set) var zoneMinutes = [Double](repeating: 0, count: 6)

    public init() {}

    /// Per-minute heart rate.
    public init(minutes: [ActivityMinute], zones: HeartRateZones) {
        for case let bpm? in minutes.map(\.heartRate) { zoneMinutes[zones.zone(Double(bpm))] += 1 }
    }

    /// Roughly per-second heart rate, as workouts have. Gaps longer than 10 seconds aren't filled in.
    public init(readings: [Reading], zones: HeartRateZones) {
        for (a, b) in zip(readings, readings.dropFirst()) where b.time > a.time {
            zoneMinutes[zones.zone(a.value)] += Double(min(b.time - a.time, 10)) / 60
        }
    }

    public var load: Double { zoneMinutes.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element } }
    public var score: Double { Self.score(load: load) }

    public static func score(load: Double) -> Double { min(100, 100 * log(load + 1) / log(7201)) }
}

/// The last week's load against the last four weeks'.
public struct TrainingLoad: Equatable, Sendable {
    public enum State: Sendable { case building, low, steady, high }

    public let acute: Double
    public let chronic: Double
    public let state: State

    /// - Parameter loads: one value per day, oldest first, ending today. Nil when the strap wasn't worn.
    public init(loads: [Double?]) {
        let month = loads.suffix(28).compactMap { $0 }
        acute = loads.suffix(7).compactMap { $0 }.mean ?? 0
        chronic = month.mean ?? 0
        guard month.count >= 14, chronic >= 1 else { state = .building; return }
        switch acute / chronic {
        case ..<0.8: state = .low
        case ...1.3: state = .steady
        default: state = .high
        }
    }

    public var ratio: Double? { chronic >= 1 ? acute / chronic : nil }
}
