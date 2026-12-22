import Foundation
import HelioProtocol

/// Everything recorded on one local day, plus the main sleep that ended on it.
public struct DayInput: Sendable {
    public let day: Date
    public var minutes: [ActivityMinute]
    public var sleep: SleepRecord?
    /// Minute data covering the sleep, which usually starts the evening before.
    public var sleepMinutes: [ActivityMinute]
    public var nightReadings: NightReadings
    public var stress: [Reading]

    public init(
        day: Date, minutes: [ActivityMinute] = [], sleep: SleepRecord? = nil, sleepMinutes: [ActivityMinute] = [],
        nightReadings: NightReadings = NightReadings(), stress: [Reading] = []
    ) {
        self.day = day
        self.minutes = minutes
        self.sleep = sleep
        self.sleepMinutes = sleepMinutes
        self.nightReadings = nightReadings
        self.stress = stress
    }
}

public struct DaySummary: Equatable, Identifiable, Sendable {
    public let day: Date
    public let steps: Int
    /// Nil when there's no heart rate for the day.
    public let effort: Effort?
    public let zones: HeartRateZones
    public let averageHeartRate: Double?
    public let maxHeartRate: Int?
    public let night: Night?
    public let napMinutes: Double
    public let rest: Rest?
    public let charge: Charge?
    /// Nights of HRV still needed before Charge appears; 0 once it can.
    public let nightsUntilCharge: Int
    public let stress: Double?
    public let trainingLoad: TrainingLoad
    /// Minutes of sleep owed after this day's night, and the need for the night to come.
    public let sleepDebt: Double
    public let sleepNeed: Double

    public var id: Date { day }
}

public enum Summarizer {
    /// Scores every day against the ones before it, so a past day shows what that morning would have shown.
    ///
    /// - Parameter inputs: one per calendar day, oldest first, without gaps.
    public static func summarize(_ inputs: [DayInput], profile: Profile, calendar: Calendar = .current) -> [DaySummary] {
        var nights: [Night] = []
        var bedtimes: [Double] = []
        var loads: [Double?] = []
        var resting: [Double] = []
        let goal = profile.sleepGoalHours * 60

        return inputs.map { input in
            var night: Night?
            var rest: Rest?
            var charge: Charge?
            let waiting = Charge.nightsUntilReady(earlier: nights)

            if let sleep = input.sleep, !sleep.main.isEmpty {
                let current = Night(sleep: sleep, minutes: input.sleepMinutes, readings: input.nightReadings)
                let bedtime = (Double(current.start) - input.day.timeIntervalSince1970) / 60
                // Scored against the plain goal: last week's debt shouldn't make a normal night look bad.
                rest = Rest(night: current, needMinutes: goal, bedtime: bedtime, earlierBedtimes: bedtimes)
                charge = Charge(night: current, rest: rest?.score, earlier: nights)
                night = current
                nights.append(current)
                bedtimes.append(bedtime)
                if let value = current.restingHeartRate { resting.append(value) }
            }

            let zones = HeartRateZones(
                resting: Array(resting.suffix(14)).median ?? 60,
                maximum: profile.maxHeartRate(inYear: calendar.component(.year, from: input.day))
            )
            let rates = input.minutes.compactMap(\.heartRate)
            let effort = rates.isEmpty ? nil : Effort(minutes: input.minutes, zones: zones)
            loads.append(effort?.load)
            let debt = SleepNeed.debt(asleep: nights.map(\.minutesAsleep), goal: goal)
            return DaySummary(
                day: input.day, steps: input.minutes.reduce(0) { $0 + $1.steps }, effort: effort, zones: zones,
                averageHeartRate: rates.map(Double.init).mean, maxHeartRate: rates.max(), night: night,
                napMinutes: input.sleep?.naps.reduce(0) { $1.kind == .awake ? $0 : $0 + Double($1.end - $1.start) / 60 } ?? 0,
                rest: rest, charge: charge, nightsUntilCharge: waiting, stress: input.stress.map(\.value).mean,
                trainingLoad: TrainingLoad(loads: loads), sleepDebt: debt,
                sleepNeed: SleepNeed.tonight(goal: goal, debt: debt, effort: effort?.score ?? 0)
            )
        }
    }
}

/// The day in a sentence, with the reasons behind it.
public struct Insight: Equatable, Sendable {
    public let headline: String
    public let reasons: [String]

    public init(_ day: DaySummary) {
        var reasons: [String] = []
        for driver in day.charge?.drivers ?? [] {
            switch (driver.signal, driver.effect) {
            case (.hrv, ...(-1)): reasons.append("Your HRV was below your usual range.")
            case (.hrv, 1...): reasons.append("Your HRV was above your usual range.")
            case (.restingHeartRate, ...(-1)): reasons.append("Your resting heart rate was higher than usual.")
            case (.restingHeartRate, 1...): reasons.append("Your resting heart rate was lower than usual.")
            case (.respiration, ...(-1)): reasons.append("You breathed faster than usual in your sleep.")
            case (.skinTemperature, ...(-1)): reasons.append("Your skin temperature was away from your usual.")
            default: break
            }
        }
        if day.sleepDebt >= 180 { reasons.append("You're behind on sleep over the last week.") }
        if day.trainingLoad.state == .high { reasons.append("This week's load is well above your last four weeks.") }

        switch day.charge?.band {
        case .high? where day.trainingLoad.state == .high: headline = "Recovered, but you've been piling it on"
        case .high?: headline = "Recovered and ready for a hard day"
        case .medium?: headline = "Holding steady: train, but keep some back"
        case .low?: headline = "Run down: make today an easy one"
        case nil where day.night == nil: headline = "No sleep recorded for this day"
        case nil where day.nightsUntilCharge > 0:
            let n = day.nightsUntilCharge
            headline = "Learning your normal: \(n) more \(n == 1 ? "night" : "nights") to go"
        case nil: headline = "Not enough heart data last night to score recovery"
        }
        self.reasons = reasons
    }
}
