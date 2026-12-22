import Foundation

/// How recovered you are this morning, 0–100: last night against your own normal.
///
/// Heart-rate variability leads, as it does in the recovery literature; the weights and the curve are this
/// app's choice. It isn't WHOOP's or Zepp's number and won't match them.
public struct Charge: Equatable, Sendable {
    public enum Band: Sendable { case low, medium, high }

    public struct Driver: Equatable, Identifiable, Sendable {
        public enum Signal: String, Sendable { case hrv, restingHeartRate, sleep, respiration, skinTemperature }

        public let signal: Signal
        public let value: Double
        /// Your normal; nil for sleep, which is scored on its own scale.
        public let usual: Double?
        /// Spreads away from normal. Positive helps recovery.
        public let effect: Double
        public var id: Signal { signal }
    }

    public let score: Double
    public let drivers: [Driver]

    public var band: Band { Self.band(score) }
    public static func band(_ score: Double) -> Band { score >= 67 ? .high : score >= 34 ? .medium : .low }

    private static let weights: [Driver.Signal: Double] = [
        .hrv: 0.5, .restingHeartRate: 0.2, .sleep: 0.2, .respiration: 0.05, .skinTemperature: 0.05,
    ]

    /// Nights with HRV still needed before there's a baseline to score against.
    public static func nightsUntilReady(earlier: [Night]) -> Int {
        max(0, Baseline.minimumNights - earlier.lazy.filter { $0.hrv != nil }.count)
    }

    /// Nil without last night's HRV or a baseline for it: sleep alone doesn't tell recovery.
    public init?(night: Night, rest: Double?, earlier: [Night]) {
        guard let hrv = night.hrv,
              // RMSSD is skewed, so it's compared on a log scale (Plews et al. 2013).
              let usualHRV = Baseline(earlier.compactMap { $0.hrv.map { log($0) } }, floor: 0.08) else { return nil }
        var drivers = [Driver(signal: .hrv, value: hrv, usual: exp(usualHRV.center), effect: usualHRV.z(log(hrv)))]

        func add(_ signal: Driver.Signal, _ path: KeyPath<Night, Double?>, floor: Double, effect: (Double) -> Double) {
            guard let value = night[keyPath: path],
                  let usual = Baseline(earlier.compactMap { $0[keyPath: path] }, floor: floor) else { return }
            drivers.append(Driver(signal: signal, value: value, usual: usual.center, effect: effect(usual.z(value))))
        }
        add(.restingHeartRate, \.restingHeartRate, floor: 2) { -$0 }
        if let rest { drivers.append(Driver(signal: .sleep, value: rest, usual: nil, effect: min(1.5, max(-3, (rest - 75) / 12)))) }
        // Faster breathing counts against you; slower isn't a bonus. Temperature counts in both directions.
        add(.respiration, \.respiration, floor: 0.5) { -max(0, $0) }
        add(.skinTemperature, \.skinTemperature, floor: 0.2) { -max(0, abs($0) - 1) }

        self.drivers = drivers
        let total = drivers.reduce(0) { $0 + Self.weights[$1.signal]! }
        let z = drivers.reduce(0) { $0 + $1.effect * Self.weights[$1.signal]! } / total
        // A normal night lands near 60.
        score = 100 / (1 + exp(-1.4 * (z + 0.29)))
    }

    /// Effort that suits this recovery, on the 0–100 effort scale.
    public var suggestedEffort: ClosedRange<Double> {
        switch band {
        case .high: return 55...75
        case .medium: return 40...55
        case .low: return 0...35
        }
    }
}
