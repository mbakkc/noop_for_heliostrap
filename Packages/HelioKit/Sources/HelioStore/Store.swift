import Foundation
import HelioAnalytics
import HelioProtocol

/// Everything the strap has sent, in one SQLite file on the phone.
public actor Store {
    private let db: SQLite

    /// - Parameter path: a file, or `:memory:`.
    public init(path: String) throws {
        db = try SQLite(path: path)
        try db.execute("""
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS minute (
            time INTEGER PRIMARY KEY, worn INTEGER NOT NULL, intensity INTEGER NOT NULL,
            steps INTEGER NOT NULL, heart_rate INTEGER
        );
        CREATE TABLE IF NOT EXISTS reading (
            type INTEGER NOT NULL, time INTEGER NOT NULL, value REAL NOT NULL, PRIMARY KEY (type, time)
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS sleep (day INTEGER PRIMARY KEY, record TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS workout (start INTEGER PRIMARY KEY, record TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS cursor (type INTEGER PRIMARY KEY, next INTEGER NOT NULL);
        PRAGMA user_version = 1;
        """)
    }

    private func json<T: Encodable>(_ value: T) throws -> SQLite.Value {
        .text(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
    }

    // MARK: - Writing

    /// Saves a batch and where to continue, together: an interrupted sync never skips data.
    public func save(_ batch: HistoryBatch, type: HistoryType, next: Int?) throws {
        try db.transaction {
            switch batch {
            case .activity(let minutes):
                for m in minutes {
                    try db.run(
                        "INSERT OR REPLACE INTO minute VALUES (?, ?, ?, ?, ?)",
                        .int(m.time), .int(m.isWorn ? 1 : 0), .int(m.intensity), .int(m.steps), .init(m.heartRate)
                    )
                }
            case .readings(let readings):
                for r in readings {
                    try db.run("INSERT OR REPLACE INTO reading VALUES (?, ?, ?)", .int(type.rawValue), .int(r.time), .real(r.value))
                }
            case .sleep(let records):
                // The strap starts each day with an empty record and re-sends the day as it learns more.
                for r in records { try db.run("INSERT OR REPLACE INTO sleep VALUES (?, ?)", .int(r.day), try json(r)) }
            case .workout(let w):
                try db.run("INSERT OR REPLACE INTO workout VALUES (?, ?)", .int(w.start), try json(w))
            }
            if let next { try db.run("INSERT OR REPLACE INTO cursor VALUES (?, ?)", .int(type.rawValue), .int(next)) }
        }
    }

    public func eraseEverything() throws {
        try db.transaction {
            for table in ["minute", "reading", "sleep", "workout", "cursor"] { try db.execute("DELETE FROM \(table)") }
        }
        try db.execute("VACUUM")
    }

    // MARK: - Reading

    public func cursor(_ type: HistoryType) throws -> Int? {
        var next: Int?
        try db.query("SELECT next FROM cursor WHERE type = ?", [.int(type.rawValue)]) { next = $0.int(0) }
        return next
    }

    public func minutes(from: Int, to: Int) throws -> [ActivityMinute] {
        var out: [ActivityMinute] = []
        try db.query(
            "SELECT time, worn, intensity, steps, heart_rate FROM minute WHERE time >= ? AND time < ? ORDER BY time",
            [.int(from), .int(to)]
        ) {
            out.append(ActivityMinute(
                time: $0.int(0), isWorn: $0.int(1) == 1, intensity: $0.int(2), steps: $0.int(3), heartRate: $0.optionalInt(4)
            ))
        }
        return out
    }

    public func readings(_ type: HistoryType, from: Int, to: Int) throws -> [Reading] {
        var out: [Reading] = []
        try db.query(
            "SELECT time, value FROM reading WHERE type = ? AND time >= ? AND time < ? ORDER BY time",
            [.int(type.rawValue), .int(from), .int(to)]
        ) { out.append(Reading(time: $0.int(0), value: $0.real(1))) }
        return out
    }

    public func workouts() throws -> [WorkoutRecord] {
        try decoded("SELECT record FROM workout ORDER BY start DESC")
    }

    private func sleeps() throws -> [SleepRecord] { try decoded("SELECT record FROM sleep ORDER BY day") }

    private func decoded<T: Decodable>(_ sql: String) throws -> [T] {
        var out: [T] = []
        let decoder = JSONDecoder()
        try db.query(sql) { out.append(try decoder.decode(T.self, from: Data($0.text(0).utf8))) }
        return out
    }

    /// One input per calendar day from the first day with data (at most `limit` ago) to today.
    public func days(until now: Date = Date(), limit: Int = 120, calendar: Calendar = .current) throws -> [DayInput] {
        let today = calendar.startOfDay(for: now)
        let sleeps = Dictionary(try sleeps().filter { !$0.main.isEmpty || !$0.naps.isEmpty }.map { record in
            // A night counts for the day it ended on, wherever the phone is now.
            let end = record.main.last?.end ?? record.day
            return (calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(end))), record)
        }, uniquingKeysWith: { a, b in span(a) >= span(b) ? a : b })

        var first: Int?
        try db.query("SELECT MIN(time) FROM minute") { first = $0.optionalInt(0) }
        let starts = [first.map { Date(timeIntervalSince1970: TimeInterval($0)) }, sleeps.keys.min()].compactMap { $0 }
        guard let earliest = starts.min(), let oldest = calendar.date(byAdding: .day, value: 1 - limit, to: today) else {
            return []
        }
        var inputs: [DayInput] = []
        var day = max(calendar.startOfDay(for: earliest), oldest)
        while day <= today {
            guard let following = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            let from = Int(day.timeIntervalSince1970), to = Int(following.timeIntervalSince1970)
            var input = DayInput(day: day, minutes: try minutes(from: from, to: to), sleep: sleeps[day])
            input.stress = try readings(.stress, from: from, to: to)
            if let main = sleeps[day]?.main, let start = main.first?.start, let end = main.last?.end {
                input.sleepMinutes = try minutes(from: start, to: end)
                input.nightReadings.rmssd = try readings(.rmssd, from: start, to: end)
                input.nightReadings.respiration = try readings(.respiration, from: start, to: end)
                input.nightReadings.skinTemperature = try readings(.skinTemperature, from: start, to: end)
                input.nightReadings.spO2 = try readings(.sleepSpO2, from: start, to: end)
                input.nightReadings.strapRestingHeartRate = try readings(.restingHeartRate, from: from, to: to).last?.value
            }
            inputs.append(input)
            day = following
        }
        return inputs
    }

    private nonisolated func span(_ record: SleepRecord) -> Int {
        (record.main.last?.end ?? 0) - (record.main.first?.start ?? 0)
    }

    // MARK: - Export

    /// Writes one CSV per kind of data and returns the files.
    public func exportCSV(to directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        func time(_ epoch: Int) -> String { formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch))) }
        func write(_ name: String, _ header: String, _ rows: [String]) throws -> URL {
            let url = directory.appendingPathComponent(name)
            try Data(([header] + rows).joined(separator: "\n").appending("\n").utf8).write(to: url, options: .atomic)
            return url
        }
        func text(_ value: Int?) -> String { value.map(String.init) ?? "" }

        var readings: [String] = []
        try db.query("SELECT type, time, value FROM reading ORDER BY type, time") {
            let type = HistoryType(rawValue: $0.int(0)).map { "\($0)" } ?? "\($0.int(0))"
            readings.append("\(type),\(time($0.int(1))),\($0.real(2))")
        }
        return [
            try write("minutes.csv", "time,worn,intensity,steps,heart_rate", minutes(from: 0, to: .max).map {
                "\(time($0.time)),\($0.isWorn ? 1 : 0),\($0.intensity),\($0.steps),\(text($0.heartRate))"
            }),
            try write("readings.csv", "type,time,value", readings),
            try write("sleep.csv", "start,end,stage,nap", sleeps().flatMap { record in
                record.main.map { ($0, 0) } + record.naps.map { ($0, 1) }
            }.map { "\(time($0.start)),\(time($0.end)),\($0.kind.rawValue),\($1)" }),
            try write(
                "workouts.csv", "start,sport_code,seconds,calories,average_heart_rate,max_heart_rate",
                workouts().map {
                    "\(time($0.start)),\($0.sportCode),\($0.duration),\(text($0.calories)),\(text($0.averageHeartRate)),\(text($0.maxHeartRate))"
                }
            ),
        ]
    }
}
