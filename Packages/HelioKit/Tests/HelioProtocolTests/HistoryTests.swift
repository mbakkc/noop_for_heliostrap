import XCTest
@testable import HelioProtocol

final class HistoryTests: XCTestCase {
    private let t0 = 1_760_000_000
    private let dubai = TimeZone(secondsFromGMT: 4 * 3600)!

    private func parse(_ type: HistoryType, _ payload: Bytes, size: Int? = nil) throws -> (HistoryBatch, next: Int?) {
        try HistoryParser.parse(
            type, HistoryChunk(payload: payload, headerTime: t0, size: size ?? payload.count), timeZone: dubai
        )
    }

    private func readings(_ type: HistoryType, _ payload: Bytes) throws -> [Reading] {
        guard case .readings(let r) = try parse(type, payload).0 else { XCTFail("not readings"); return [] }
        return r
    }

    private func bytes(_ build: (inout ByteWriter) -> Void) -> Bytes {
        var w = ByteWriter()
        build(&w)
        return w.bytes
    }

    func testTimeRoundTrips() throws {
        for zone in ["Asia/Dubai", "America/St_Johns", "Asia/Kathmandu", "Europe/Paris", "UTC"] {
            for epoch in [0, 951_782_400, 1_709_164_800, 1_760_000_000, 1_792_141_453, 4_102_444_799] {
                let t = StrapTime(epoch: epoch, timeZone: TimeZone(identifier: zone)!)
                XCTAssertEqual(t.epoch, epoch, zone)
                var r = ByteReader(t.bytes)
                XCTAssertEqual(try StrapTime(&r), t)
            }
        }
        // As read back from a real strap: 2026-10-18 13:11:41, a Sunday, UTC+4.
        let date = Date(timeIntervalSince1970: 1_792_314_701)
        XCTAssertEqual(StrapTime.setClock(date, timeZone: dubai).hex, "05ea070a120d0b2900000010")
    }

    func testActivity() throws {
        // Not worn, then a worn minute, then one not written yet.
        let p = Bytes(hex: "730000ff05000000 7038085705000000 ffffffffffffffff")!
        let (batch, next) = try parse(.activity, p, size: 3)
        guard case .activity(let minutes) = batch else { return XCTFail("not activity") }
        XCTAssertEqual(minutes, [
            ActivityMinute(time: t0, isWorn: false, intensity: 0, steps: 0, heartRate: nil),
            ActivityMinute(time: t0 + 60, isWorn: true, intensity: 0x38, steps: 8, heartRate: 87),
        ])
        XCTAssertEqual(next, t0 + 120)
        XCTAssertNil(try parse(.activity, Bytes(repeating: 0xFF, count: 16), size: 2).next)
        XCTAssertNil(try parse(.activity, [], size: 0).next)
        // Four-byte records are told apart by the count in the header.
        XCTAssertEqual(try parse(.activity, Bytes(p[..<16]), size: 4).0.count, 4)
    }

    func testStampedReadings() throws {
        let hrv = bytes { w in w.u32(t0 + 5); w.u8(16); w.u8(61); w.u32(t0 + 300); w.u8(16); w.u8(58); w.u8(1) }
        XCTAssertEqual(try readings(.rmssd, hrv), [Reading(time: t0 + 5, value: 61), Reading(time: t0 + 300, value: 58)])
        XCTAssertEqual(try parse(.rmssd, hrv).next, t0 + 301)
        let sdnn = bytes { w in w.u32(t0); w.u8(16); w.u32(7250) }
        XCTAssertEqual(try readings(.sdnn, sdnn), [Reading(time: t0, value: 72.5)])
        let resting = bytes { w in w.u32(t0); w.u8(16); w.u8(52); w.u32(t0 + 9); w.u8(16); w.u8(255) }
        XCTAssertEqual(try readings(.restingHeartRate, resting), [Reading(time: t0, value: 52)])
        // An unusable value still moves the cursor on.
        XCTAssertEqual(try parse(.restingHeartRate, resting).next, t0 + 10)
        let breath = bytes { w in w.u32(t0); [16, 15, 9, 1].forEach { w.u8($0) } }
        XCTAssertEqual(try readings(.respiration, breath), [Reading(time: t0, value: 15)])
    }

    func testMinuteSeries() throws {
        XCTAssertEqual(
            try readings(.stress, [40, 0xFF, 0, 72]), [Reading(time: t0, value: 40), Reading(time: t0 + 180, value: 72)]
        )
        XCTAssertEqual(try parse(.stress, [40, 0xFF]).next, t0 + 121)
        let temperature = Bytes(hex: "ff7f2e0d5a5a5a5a ff7fff7f5a5a5a5a ff7f98085a5a5a5a")!
        XCTAssertEqual(
            try readings(.skinTemperature, temperature), [Reading(time: t0, value: 33.74), Reading(time: t0 + 120, value: 22)]
        )
    }

    func testSpO2Versions() throws {
        let plain = bytes { w in w.u32(t0); w.u8(0x80 | 97); w.u32(t0 + 60); w.u8(127) }
        XCTAssertEqual(try readings(.spO2, plain), [Reading(time: t0, value: 97)])
        let v2 = bytes { w in w.u8(2); w.u32(t0 + 1); w.u8(95); w.append(Bytes(repeating: 96, count: 60)) }
        XCTAssertEqual(try readings(.spO2, v2), [Reading(time: t0 + 1, value: 95)])
        let night = bytes { w in w.u8(2); w.u32(t0); w.u8(94); w.append(Bytes(repeating: 0, count: 25)) }
        XCTAssertEqual(try readings(.sleepSpO2, night), [Reading(time: t0, value: 94)])
        XCTAssertThrowsError(try readings(.spO2, bytes { w in w.u8(9); w.u32(t0); w.u8(95) }))
    }

    private func sleepRecord(
        belongs: Int, version: Int = 2, hasMain: Bool = true, start: Int = 0, end: Int = 0,
        stages: [(Int, Int, Int)] = [], naps: [(Int, Int, Int)] = []
    ) -> Bytes {
        bytes { w in
            w.u32(belongs + 9 * 3600)
            w.u32(belongs)
            w.u8(version)
            w.u8(hasMain ? 1 : 0)
            [start, end, start, end].forEach { w.u16($0) }
            [1, 1, 0, 58, 84, 0].forEach { w.u8($0) }
            w.append(Bytes(repeating: 0, count: 60))
            w.u8(stages.count)
            w.u8(0)
            for list in [stages, naps] {
                for i in 0..<50 {
                    let s = i < list.count ? list[i] : (0, 0, 0)
                    w.u16(s.0)
                    w.u16(s.1)
                    w.u8(s.2)
                }
            }
            w.append(Bytes(repeating: 0, count: 8))
        }
    }

    func testSleep() throws {
        // 2026-10-16 00:00 in Dubai.
        let midnight = 1_792_094_400
        let p = sleepRecord(
            belongs: midnight, start: 1410, end: 1859,
            stages: [(1410, 1499, 4), (1500, 1799, 5), (1800, 1829, 8), (1830, 1859, 7)],
            naps: [(2280, 2309, 4), (1600, 1620, 4)]
        )
        XCTAssertEqual(p.count, 594)
        let (batch, next) = try parse(.sleep, p + Bytes(repeating: 0, count: 100))
        guard case .sleep(let records) = batch else { return XCTFail("not sleep") }
        let night = try XCTUnwrap(records.first)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(night.day, midnight)
        XCTAssertEqual(night.main.map(\.kind), [.light, .deep, .rem, .awake])
        XCTAssertEqual(night.main.first?.start, midnight - 30 * 60)
        XCTAssertEqual(night.main.last?.end, midnight + 7 * 3600)
        XCTAssertEqual(night.strapScore, 84)
        // The nap inside the night is dropped, the afternoon one kept.
        XCTAssertEqual(night.naps.map(\.start), [midnight + 14 * 3600])
        XCTAssertEqual(next, midnight + 9 * 3600 + 1)
    }

    func testEmptyMidnightSleepRecord() throws {
        let (batch, _) = try parse(.sleep, sleepRecord(belongs: 1_792_094_400, hasMain: false, end: 0xFFFF))
        guard case .sleep(let records) = batch else { return XCTFail("not sleep") }
        XCTAssertEqual(records.first?.main, [])
        XCTAssertNil(records.first?.strapScore)
    }

    /// Captured from a Helio Strap on firmware 3.25.0.3 (see ATTRIBUTION.md).
    func testRealWorkout() throws {
        func fixture(_ name: String) throws -> Bytes {
            Bytes(try Data(contentsOf: Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "bin")!))
        }
        guard case .workout(let w) = try parse(.workout, try fixture("summary_5")).0 else { return XCTFail("not a workout") }
        XCTAssertEqual(w.start, 1_792_141_453)
        XCTAssertEqual(w.sportCode, 223)
        XCTAssertEqual(w.duration, 530)
        XCTAssertEqual(w.calories, 66)
        XCTAssertEqual(w.averageHeartRate, 119)
        XCTAssertEqual(w.maxHeartRate, 132)
        XCTAssertEqual(w.strapLoad, 6)
        let heart = try HistoryParser.workoutHeartRate(try fixture("detail_6"))
        XCTAssertEqual(heart.count, 1307)
        XCTAssertEqual(heart.first, Reading(time: 1_792_141_453, value: 96))
        XCTAssertEqual(heart.last?.time, 1_792_142_763)
    }

    func testGarbageNeverCrashes() {
        for type in HistoryType.allCases {
            for _ in 0..<300 {
                var junk = (0..<Int.random(in: 0...1300)).map { _ in UInt8.random(in: 0...255) }
                if type == .workout, junk.count > 2 { (junk[0], junk[1]) = (0, 0x80) }
                _ = try? parse(type, junk)
                _ = try? HistoryParser.workoutHeartRate(junk)
            }
        }
    }

    func testMessages() {
        XCTAssertEqual(StepTotals(message: Bytes(hex: "070ced000000b10000000e000000")!).map { [$0.steps, $0.meters, $0.calories] }, [237, 177, 14])
        XCTAssertNil(StepTotals(message: [0x06, 0x01, 0x01]))
        XCTAssertEqual(Battery(message: [4, 1, 80, 1]), Battery(level: 80, isCharging: true))
        XCTAssertEqual(Battery(message: [5, 0, 63]), Battery(level: 63, isCharging: false))
        XCTAssertEqual(HeartRate.parseMeasurement([0x00, 72]), 72)
        XCTAssertEqual(HeartRate.parseMeasurement([0x01, 72, 0]), 72)
        XCTAssertNil(HeartRate.parseMeasurement([0x04, 72]))
        XCTAssertNil(HeartRate.parseMeasurement([0x00]))
        XCTAssertEqual(Vibration.play([150, 150, 150]).hex, "0300010102960096009600" + "0000")
    }

    func testAlarms() throws {
        let support = try XCTUnwrap(AlarmCodec.support([0x02, 3, 10, 1, 1, 1]))
        var alarm = StrapAlarm(index: 2, hour: 6, minute: 45, days: StrapAlarm.weekdays, isSmart: true)
        alarm.title = "Up"
        let saved = AlarmCodec.save(alarm, isNew: true, hasTitles: true)
        XCTAssertEqual(saved.hex, "030155700005" + "02062d1f0000000100")
        XCTAssertEqual(try AlarmCodec.alarms([0x0A, 1] + saved[2...], hasTitles: support.hasTitles), [alarm])
        XCTAssertThrowsError(try AlarmCodec.alarms([0x0A, 3, 0], hasTitles: false))
    }
}
