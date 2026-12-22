import Foundation
import HelioProtocol

/// Brings the store up to date with the strap.
public enum HistorySync {
    public struct Result: Equatable, Sendable {
        public var records = 0
        /// Kinds that failed, with why. The others were still synced.
        public var failures: [String] = []
        public init() {}
    }

    /// - Parameter progress: called before each kind, with how far along the sync is from 0 to 1.
    public static func run(
        session: StrapSession, store: Store, now: Date = Date(), timeZone: TimeZone = .current,
        progress: @Sendable (Double) async -> Void = { _ in }
    ) async throws -> Result {
        var result = Result()
        let now = Int(now.timeIntervalSince1970)
        for (i, type) in HistoryType.allCases.enumerated() {
            await progress(Double(i) / Double(HistoryType.allCases.count))
            do {
                result.records += try await sync(type, session, store, now, timeZone)
            } catch let error as StoreError {
                throw error
            } catch StrapError.disconnected {
                throw StrapError.disconnected
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.failures.append("\(type): \(error.localizedDescription)")
            }
        }
        return result
    }

    private static func sync(
        _ type: HistoryType, _ session: StrapSession, _ store: Store, _ now: Int, _ timeZone: TimeZone
    ) async throws -> Int {
        var cursor = try await store.cursor(type) ?? now - type.initialDays * 86_400
        var count = 0
        // Bounded, in case a strap keeps finding something new to say.
        for _ in 0..<500 {
            try Task.checkCancellation()
            guard let (batch, next) = try await session.history(type, since: cursor, timeZone: timeZone) else { break }
            // A strap that lost its clock can date records in the future. Following them would skip real ones.
            guard (next ?? 0) <= now + 86_400 else { throw StrapError.transfer("records are dated in the future") }
            let moved = next.map { $0 > cursor } ?? false
            try await store.save(batch, type: type, next: moved ? next : nil)
            count += batch.count
            guard moved, let next else { break }
            cursor = next
        }
        return count
    }
}
