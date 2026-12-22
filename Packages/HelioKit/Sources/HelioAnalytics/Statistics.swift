import Foundation

extension Collection where Element == Double {
    var mean: Double? { isEmpty ? nil : reduce(0, +) / Double(count) }

    var median: Double? {
        let sorted = self.sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}

/// What's normal for you: the centre and spread of recent nights.
///
/// Median and median absolute deviation, so that one odd night doesn't move it. `floor` keeps a very steady
/// person from being scored on noise smaller than the sensor's own error.
public struct Baseline: Equatable, Sendable {
    public static let window = 28
    public static let minimumNights = 5

    public let center: Double
    public let spread: Double

    init?(_ history: [Double], floor: Double) {
        let recent = history.suffix(Self.window)
        guard recent.count >= Self.minimumNights, let center = Array(recent).median else { return nil }
        self.center = center
        spread = Swift.max(floor, 1.4826 * (recent.map { abs($0 - center) }.median ?? 0))
    }

    /// How many spreads `value` sits above normal, limited to ±3.
    func z(_ value: Double) -> Double { Swift.min(3, Swift.max(-3, (value - center) / spread)) }
}
