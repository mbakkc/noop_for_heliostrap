import HelioStore
import XCTest
@testable import HelioProtocol

final class SyncTests: XCTestCase {
    private let t0 = 1_760_000_000
    private let minute = Bytes(hex: "7038085705000000")!

    private func connect() async throws -> (StrapSession, FakeStrap, Store) {
        let key = "00112233445566778899aabbccddeeff"
        let strap = FakeStrap(key: key)
        let session = StrapSession(link: strap)
        await strap.attach(session)
        try await session.authenticate(with: AuthKey(key)!)
        return (session, strap, try Store(path: ":memory:"))
    }

    func testSecondSyncOnlyFetchesWhatIsNew() async throws {
        let (session, strap, store) = try await connect()
        let now = Date(timeIntervalSince1970: Double(t0 + 3600))
        await strap.add(1, time: t0, Bytes(repeatElement(minute, count: 10).joined()), size: 10)
        await strap.add(19, time: t0, [40, 41, 42], size: 3)
        let first = try await HistorySync.run(session: session, store: store, now: now)
        XCTAssertEqual(first.records, 13)
        XCTAssertEqual(first.failures, [])
        let again = try await HistorySync.run(session: session, store: store, now: now)
        XCTAssertEqual(again.records, 0)
        await strap.add(1, time: t0 + 600, minute, size: 1)
        let third = try await HistorySync.run(session: session, store: store, now: now)
        XCTAssertEqual(third.records, 1)
        let stored = try await store.minutes(from: 0, to: .max)
        XCTAssertEqual(stored.count, 11)
    }

    func testRecordsFromTheFutureAreLeftOut() async throws {
        let (session, strap, store) = try await connect()
        await strap.add(1, time: t0 + 90 * 86_400, minute, size: 1)
        await strap.add(19, time: t0, [40], size: 1)
        let result = try await HistorySync.run(session: session, store: store, now: Date(timeIntervalSince1970: Double(t0 + 3600)))
        XCTAssertEqual(result.records, 1, "other kinds still sync")
        XCTAssertEqual(result.failures.count, 1)
        let cursor = try await store.cursor(.activity)
        XCTAssertNil(cursor)
    }

    func testDisconnectStopsTheSync() async throws {
        let (session, _, store) = try await connect()
        await session.close()
        do {
            _ = try await HistorySync.run(session: session, store: store)
            XCTFail("synced without a strap")
        } catch { XCTAssertEqual(error as? StrapError, .disconnected) }
    }
}
