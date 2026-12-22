import HelioProtocol
import XCTest
@testable import HelioAnalytics

final class AnalyticsTests: XCTestCase {
    private let zones = HeartRateZones(resting: 50, maximum: 190)
    private var utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func minutes(_ bpm: Int?, _ count: Int, from start: Int = 0) -> [ActivityMinute] {
        (0..<count).map { ActivityMinute(time: start + $0 * 60, isWorn: true, intensity: 0, steps: 10, heartRate: bpm) }
    }

    func testZones() {
        // Reserve is 140, so zone 1 starts at 120 and each zone is 14 wide.
        XCTAssertEqual([60, 119, 120, 133, 134, 148, 162, 176, 210].map { zones.zone($0) }, [0, 0, 1, 1, 2, 3, 4, 5, 5])
        for zone in 1...5 {
            XCTAssertEqual(zones.zone(Double(zones.lowerBound(of: zone))), zone)
            XCTAssertEqual(zones.zone(Double(zones.lowerBound(of: zone) - 1)), zone - 1)
        }
    }

    func testMaxHeartRate() {
        XCTAssertEqual(Profile(birthYear: 1986).maxHeartRate(inYear: 2026), 180, accuracy: 1e-9)
        XCTAssertEqual(Profile(birthYear: 1986, measuredMaxHeartRate: 192).maxHeartRate(inYear: 2026), 192)
    }

    func testEffort() {
        XCTAssertEqual(Effort(minutes: minutes(70, 900), zones: zones).score, 0)
        let hour = Effort(minutes: minutes(150, 60) + minutes(nil, 30), zones: zones)
        XCTAssertEqual(hour.zoneMinutes, [0, 0, 0, 60, 0, 0])
        XCTAssertEqual(hour.score, 100 * log(181) / log(7201), accuracy: 1e-9)
        XCTAssertEqual(Effort(minutes: minutes(190, 1440), zones: zones).score, 100, accuracy: 1e-9)
        // The same hour as a workout, second by second, with a gap that mustn't be counted.
        let seconds = (0...3600).map { Reading(time: $0, value: 150) } + [Reading(time: 90_000, value: 150)]
        XCTAssertEqual(Effort(readings: seconds, zones: zones).load, 180 + 0.5, accuracy: 1e-6)
    }

    func testTrainingLoad() {
        XCTAssertEqual(TrainingLoad(loads: Array(repeating: 100, count: 10)).state, .building)
        XCTAssertEqual(TrainingLoad(loads: Array(repeating: 100, count: 28)).state, .steady)
        XCTAssertEqual(TrainingLoad(loads: Array(repeating: 50, count: 21) + Array(repeating: 150, count: 7)).state, .high)
        XCTAssertEqual(TrainingLoad(loads: Array(repeating: 100, count: 21) + Array(repeating: 20, count: 7)).state, .low)
        // A day without the strap isn't a rest day.
        XCTAssertEqual(TrainingLoad(loads: Array(repeating: 100, count: 25) + [nil, nil, nil]).acute, 100)
    }

    func testLowestHalfHour() {
        let night = minutes(60, 100) + minutes(48, 30, from: 6000) + minutes(62, 60, from: 7800)
        XCTAssertEqual(Night.lowestHalfHour(night)!, 48, accuracy: 1e-9)
        XCTAssertNil(Night.lowestHalfHour(minutes(50, 19)))
        // Twenty readings spread over hours aren't a half hour.
        XCTAssertNil(Night.lowestHalfHour((0..<40).map {
            ActivityMinute(time: $0 * 600, isWorn: true, intensity: 0, steps: 0, heartRate: 50)
        }))
    }

    func testSleepNeed() {
        XCTAssertEqual(SleepNeed.debt(asleep: [480, 420, 420], goal: 480), 120)
        XCTAssertEqual(SleepNeed.debt(asleep: [420, 600, 480], goal: 480), 0)
        XCTAssertEqual(SleepNeed.tonight(goal: 480, debt: 120, effort: 20), 510)
        XCTAssertEqual(SleepNeed.tonight(goal: 480, debt: 900, effort: 100), 570)
    }

    /// A day whose night runs 23:00–07:00 with the given signals.
    private func day(
        _ index: Int, hrv: Double? = 60, heartRate: Int = 52, asleep: Double = 0.95, temperature: Double = 34, bedtimeShift: Int = 0
    ) -> DayInput {
        let midnight = 1_760_054_400 + index * 86_400
        let start = midnight - 3600 + bedtimeShift * 60, end = start + 8 * 3600
        let awake = Int(8 * 3600 * (1 - asleep)) / 60 * 60
        let deep = start + 2 * 3600, rem = deep + 90 * 60, light = rem + 90 * 60
        var readings = NightReadings()
        if let hrv { readings.rmssd = (0..<8).map { Reading(time: start + 600 + $0 * 1800, value: hrv) } }
        readings.skinTemperature = (0..<100).map { Reading(time: start + $0 * 60, value: temperature) }
        readings.respiration = [Reading(time: start + 60, value: 15)]
        return DayInput(
            day: Date(timeIntervalSince1970: TimeInterval(midnight)), minutes: minutes(80, 600, from: midnight + 8 * 3600),
            sleep: SleepRecord(day: midnight, main: [
                SleepSegment(start: start, end: deep, kind: .light), SleepSegment(start: deep, end: rem, kind: .deep),
                SleepSegment(start: rem, end: light, kind: .rem), SleepSegment(start: light, end: end - awake, kind: .light),
                SleepSegment(start: end - awake, end: end, kind: .awake),
            ]),
            sleepMinutes: minutes(heartRate, 480, from: start), nightReadings: readings
        )
    }

    private func last(_ inputs: [DayInput]) -> DaySummary {
        Summarizer.summarize(inputs, profile: Profile(), calendar: utc).last!
    }

    func testChargeNeedsABaseline() {
        let days = Summarizer.summarize((0..<7).map { day($0) }, profile: Profile(), calendar: utc)
        XCTAssertEqual(days.map { $0.charge != nil }, [false, false, false, false, false, true, true])
        XCTAssertEqual(days.map(\.nightsUntilCharge), [5, 4, 3, 2, 1, 0, 0])
        XCTAssertEqual(Insight(days[3]).headline, "Learning your normal: 2 more nights to go")
        XCTAssertNil(last((0..<10).map { day($0) } + [day(10, hrv: nil)]).charge)
    }

    func testChargeFollowsTheBody() throws {
        let usual = (0..<14).map { day($0) }
        let normal = try XCTUnwrap(last(usual + [day(14)]).charge).score
        XCTAssert((55...80).contains(normal), "\(normal)")
        func score(_ d: DayInput) throws -> Double { try XCTUnwrap(last(usual + [d]).charge).score }
        XCTAssertGreaterThan(try score(day(14, hrv: 75)), normal)
        XCTAssertLessThan(try score(day(14, hrv: 45)), normal)
        XCTAssertLessThan(try score(day(14, heartRate: 60)), normal)
        XCTAssertLessThan(try score(day(14, asleep: 0.6)), normal)
        XCTAssertLessThan(try score(day(14, temperature: 35.5)), normal)
        XCTAssertLessThan(try score(day(14, temperature: 32.5)), normal)

        let ill = last(usual + [day(14, hrv: 35, heartRate: 64, asleep: 0.7, temperature: 36)])
        XCTAssertEqual(ill.charge?.band, .low)
        XCTAssertTrue(Insight(ill).reasons.contains("Your HRV was below your usual range."))
        XCTAssertEqual(ill.charge?.drivers.first { $0.signal == .restingHeartRate }?.usual, 52)
    }

    func testRest() throws {
        let days = Summarizer.summarize((0..<6).map { day($0, bedtimeShift: $0 == 5 ? 180 : 0) }, profile: Profile(), calendar: utc)
        let night = try XCTUnwrap(days[0].night)
        XCTAssertEqual(night.minutesInBed, 480)
        XCTAssertEqual(night.minutesAsleep, 456)
        XCTAssertEqual(night.minutes(of: .deep), 90)
        XCTAssertEqual(night.efficiency, 0.95, accuracy: 1e-9)
        XCTAssertEqual(days[0].rest?.parts.count, 3)
        XCTAssertEqual(days[4].rest?.parts.last?.score, 100)
        XCTAssertEqual(days[5].rest?.parts.last?.score, 0)
        XCTAssertLessThan(days[5].rest!.score, days[4].rest!.score)
        XCTAssertEqual(days[0].steps, 6000)
        XCTAssertEqual(days[0].zones.resting, 52)
    }

    func testAnEmptyDay() {
        let empty = last([DayInput(day: Date(timeIntervalSince1970: 1_760_054_400))])
        XCTAssertNil(empty.effort)
        XCTAssertNil(empty.night)
        XCTAssertEqual(Insight(empty).headline, "No sleep recorded for this day")
    }
}
