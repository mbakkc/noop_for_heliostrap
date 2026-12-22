import HelioAnalytics
import HelioProtocol
import XCTest
@testable import HelioStore

final class StoreTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }()
    /// 2025-10-10 00:00 in Paris.
    private let midnight = 1_760_047_200

    func testBatchesAndCursorsAreKept() async throws {
        let path = NSTemporaryDirectory() + UUID().uuidString + ".sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let minute = ActivityMinute(time: midnight, isWorn: true, intensity: 3, steps: 9, heartRate: nil)
        let workout = WorkoutRecord(start: midnight, sportCode: 1, duration: 60, heartRate: [Reading(time: midnight, value: 99)])
        do {
            let store = try Store(path: path)
            try await store.save(.activity([minute]), type: .activity, next: midnight + 60)
            try await store.save(.readings([Reading(time: midnight, value: 61)]), type: .rmssd, next: nil)
            try await store.save(.workout(workout), type: .workout, next: midnight + 1)
        }
        let store = try Store(path: path)
        let minutes = try await store.minutes(from: midnight, to: midnight + 1)
        XCTAssertEqual(minutes, [minute])
        let hrv = try await store.readings(.rmssd, from: 0, to: .max)
        XCTAssertEqual(hrv, [Reading(time: midnight, value: 61)])
        let sdnn = try await store.readings(.sdnn, from: 0, to: .max)
        XCTAssertEqual(sdnn, [])
        let workouts = try await store.workouts()
        XCTAssertEqual(workouts, [workout])
        let cursors = [try await store.cursor(.activity), try await store.cursor(.rmssd)]
        XCTAssertEqual(cursors, [midnight + 60, nil])
        try await store.eraseEverything()
        let left = try await store.days(until: Date(timeIntervalSince1970: Double(midnight)), calendar: calendar)
        XCTAssertTrue(left.isEmpty)
    }

    func testANightBelongsToTheDayItEnds() async throws {
        let store = try Store(path: ":memory:")
        let start = midnight - 3600
        try await store.save(.activity((0..<60).map {
            ActivityMinute(time: start + $0 * 60, isWorn: true, intensity: 0, steps: 0, heartRate: 50)
        }), type: .activity, next: nil)
        let main = [SleepSegment(start: start, end: midnight + 7 * 3600, kind: .light)]
        try await store.save(.sleep([SleepRecord(day: midnight, main: [])]), type: .sleep, next: nil)
        try await store.save(.sleep([SleepRecord(day: midnight, main: main)]), type: .sleep, next: nil)
        try await store.save(.readings([Reading(time: start + 5, value: 60)]), type: .rmssd, next: nil)
        let days = try await store.days(until: Date(timeIntervalSince1970: Double(midnight + 40_000)), calendar: calendar)
        XCTAssertEqual(days.count, 2)
        XCTAssertNil(days[0].sleep)
        XCTAssertEqual(days[0].minutes.count, 60)
        XCTAssertEqual(days[1].sleep?.main, main)
        XCTAssertEqual(days[1].sleepMinutes.count, 60)
        XCTAssertEqual(days[1].nightReadings.rmssd.count, 1)
    }

    func testSampleDataTellsAStory() async throws {
        let store = try Store(path: ":memory:")
        let now = Date(timeIntervalSince1970: Double(midnight + 20 * 3600))
        try await SampleData.fill(store, now: now, calendar: calendar)
        let days = Summarizer.summarize(
            try await store.days(until: now, calendar: calendar), profile: Profile(), calendar: calendar
        )
        XCTAssertEqual(days.count, 36, "35 days, plus the evening before the first")
        let today = try XCTUnwrap(days.last)
        XCTAssertNotNil(today.charge)
        XCTAssertNotNil(today.rest)
        XCTAssertGreaterThan(today.steps, 3000)
        XCTAssertGreaterThan(try XCTUnwrap(today.effort).score, 20)
        XCTAssertNotNil(today.stress)
        XCTAssertEqual(Set(days.compactMap { $0.charge?.band }).count, 3, "the sample shows every band")
    }

    func testExport() async throws {
        let store = try Store(path: ":memory:")
        try await store.save(
            .activity([ActivityMinute(time: 0, isWorn: true, intensity: 1, steps: 2, heartRate: nil)]), type: .activity, next: nil
        )
        try await store.save(.readings([Reading(time: 0, value: 61)]), type: .rmssd, next: nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = try await store.exportCSV(to: directory)
        XCTAssertEqual(files.map(\.lastPathComponent), ["minutes.csv", "readings.csv", "sleep.csv", "workouts.csv"])
        XCTAssertEqual(
            try String(contentsOf: files[0], encoding: .utf8),
            "time,worn,intensity,steps,heart_rate\n1970-01-01T00:00:00Z,1,1,2,\n"
        )
        XCTAssertEqual(try String(contentsOf: files[1], encoding: .utf8), "type,time,value\nrmssd,1970-01-01T00:00:00Z,61.0\n")
    }
}
