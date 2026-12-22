import Foundation

/// The kinds of stored history this app reads, by the strap's type code.
public enum HistoryType: Int, CaseIterable, Sendable {
    case activity = 1
    case sleep = 72
    case rmssd = 73
    case sdnn = 78
    case restingHeartRate = 58
    case respiration = 56
    case sleepSpO2 = 38
    case spO2 = 37
    case stress = 19
    case skinTemperature = 46
    case workout = 5

    static let workoutDetail = 6

    /// How far back a first sync asks. The strap itself keeps minute activity for only about 43 hours.
    public var initialDays: Int {
        switch self {
        case .activity: return 3
        // One record a minute: two weeks is already a few minutes of transfer.
        case .stress, .skinTemperature: return 14
        default: return 60
        }
    }
}

/// One minute of wear.
public struct ActivityMinute: Equatable, Sendable {
    public let time: Int
    public let isWorn: Bool
    public let intensity: Int
    public let steps: Int
    public let heartRate: Int?

    public init(time: Int, isWorn: Bool, intensity: Int, steps: Int, heartRate: Int?) {
        self.time = time
        self.isWorn = isWorn
        self.intensity = intensity
        self.steps = steps
        self.heartRate = heartRate
    }
}

public struct Reading: Equatable, Codable, Sendable {
    public let time: Int
    public let value: Double

    public init(time: Int, value: Double) {
        self.time = time
        self.value = value
    }
}

public enum StageKind: String, Codable, CaseIterable, Sendable {
    case awake, light, deep, rem

    init?(code: Int) {
        switch code {
        case 4: self = .light
        case 5: self = .deep
        case 7: self = .awake
        case 8: self = .rem
        default: return nil
        }
    }
}

public struct SleepSegment: Equatable, Codable, Sendable {
    public let start: Int
    public let end: Int
    public let kind: StageKind

    public init(start: Int, end: Int, kind: StageKind) {
        self.start = start
        self.end = end
        self.kind = kind
    }
}

/// One day's sleep as staged by the strap. The strap re-sends a day when it changes; the last one wins.
public struct SleepRecord: Equatable, Codable, Sendable {
    /// Local midnight of the day the sleep counts towards.
    public let day: Int
    public let main: [SleepSegment]
    public let naps: [SleepSegment]
    public let strapScore: Int?

    public init(day: Int, main: [SleepSegment], naps: [SleepSegment] = [], strapScore: Int? = nil) {
        self.day = day
        self.main = main
        self.naps = naps
        self.strapScore = strapScore
    }
}

public struct WorkoutRecord: Equatable, Codable, Sendable {
    public let start: Int
    public let sportCode: Int
    public let duration: Int
    public let calories: Int?
    public let averageHeartRate: Int?
    public let maxHeartRate: Int?
    public let strapLoad: Int?
    /// About one reading a second, including the strap's three-minute recovery tail.
    public var heartRate: [Reading]

    public init(
        start: Int, sportCode: Int, duration: Int, calories: Int? = nil, averageHeartRate: Int? = nil,
        maxHeartRate: Int? = nil, strapLoad: Int? = nil, heartRate: [Reading] = []
    ) {
        self.start = start
        self.sportCode = sportCode
        self.duration = duration
        self.calories = calories
        self.averageHeartRate = averageHeartRate
        self.maxHeartRate = maxHeartRate
        self.strapLoad = strapLoad
        self.heartRate = heartRate
    }
}

public enum HistoryBatch: Equatable, Sendable {
    case activity([ActivityMinute])
    case readings([Reading])
    case sleep([SleepRecord])
    case workout(WorkoutRecord)

    public var count: Int {
        switch self {
        case .activity(let r): return r.count
        case .readings(let r): return r.count
        case .sleep(let r): return r.count
        case .workout: return 1
        }
    }
}

struct HistoryChunk: Equatable {
    let payload: Bytes
    let headerTime: Int
    /// Bytes for most types, records for activity.
    let size: Int
}

struct ParseError: Error, Equatable, LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

enum HistoryParser {
    /// - Returns: the records, and the time to ask from next, nil when there was nothing to move past.
    static func parse(_ type: HistoryType, _ chunk: HistoryChunk, timeZone: TimeZone) throws -> (HistoryBatch, next: Int?) {
        let p = chunk.payload, start = chunk.headerTime
        switch type {
        case .activity: return activity(chunk)
        case .sleep: return try sleep(p, timeZone)
        case .rmssd:
            return try stamped(p, 6) { r in _ = try r.i8(); return Double(try r.u8()) }
        case .sdnn:
            return try stamped(p, 9) { r in _ = try r.i8(); return Double(try r.u32()) / 100 }
        case .restingHeartRate:
            return try stamped(p, 6) { r in _ = try r.i8(); return HeartRate.valid(try r.u8()).map(Double.init) }
        case .respiration:
            return try stamped(p, 8) { r in _ = try r.i8(); return plausible(Double(try r.u8()), 4...40) }
        case .spO2:
            // The top bit marks an automatic reading.
            return try versioned(p, near: start, sizes: [1: 5, 2: 65]) { r in plausible(Double(try r.u8() & 0x7F), 80...100) }
        case .sleepSpO2:
            return try versioned(p, near: start, sizes: [1: 6, 2: 30]) { r in plausible(Double(try r.u8()), 80...100) }
        case .stress:
            let readings = p.enumerated().compactMap { i, v in
                (1...100).contains(v) ? Reading(time: start + i * 60, value: Double(v)) : nil
            }
            return (.readings(readings), p.isEmpty ? nil : start + p.count * 60 + 1)
        case .skinTemperature:
            var r = ByteReader(p)
            var readings: [Reading] = []
            let count = p.count / 8
            for i in 0..<count {
                _ = try r.i16()
                // Off the wrist the sensor reads the room, so only skin-like values count.
                let celsius = Double(try r.i16()) / 100
                _ = try r.u32()
                if (20...42).contains(celsius) { readings.append(Reading(time: start + i * 60, value: celsius)) }
            }
            return (.readings(readings), count == 0 ? nil : start + count * 60 + 1)
        case .workout:
            let workout = try workoutSummary(p, headerTime: start)
            return (.workout(workout), start + 1)
        }
    }

    private static func plausible(_ value: Double, _ range: ClosedRange<Double>) -> Double? {
        range.contains(value) ? value : nil
    }

    /// Fixed-size records that start with their own time. A trailing partial record is dropped.
    private static func stamped(
        _ p: Bytes, _ size: Int, offset: Int = 0, _ value: (inout ByteReader) throws -> Double?
    ) throws -> (HistoryBatch, next: Int?) {
        var readings: [Reading] = []
        var latest: Int?
        for at in stride(from: offset, through: p.count - size, by: size) {
            var r = ByteReader(p, at: at)
            let time = try r.u32()
            latest = max(latest ?? 0, time)
            if let v = try value(&r), v > 0 { readings.append(Reading(time: time, value: v)) }
        }
        return (.readings(readings), latest.map { $0 + 1 })
    }

    /// SpO₂ payloads may open with a version byte. The strap doesn't say, so look for where the first time sits.
    private static func versioned(
        _ p: Bytes, near headerTime: Int, sizes: [Int: Int], _ value: (inout ByteReader) throws -> Double?
    ) throws -> (HistoryBatch, next: Int?) {
        func startsNearHeader(_ at: Int) -> Bool {
            var r = ByteReader(p, at: at)
            guard let time = try? r.u32() else { return false }
            return abs(time - headerTime) <= 2 * 86_400
        }
        if let first = p.first, let size = sizes[Int(first)], startsNearHeader(1), !startsNearHeader(0) {
            return try stamped(p, size, offset: 1, value)
        }
        guard p.isEmpty || startsNearHeader(0) else { throw ParseError(reason: "unknown SpO₂ layout") }
        return try stamped(p, sizes[1]!, value)
    }

    // MARK: - Activity

    private static func activity(_ chunk: HistoryChunk) -> (HistoryBatch, next: Int?) {
        let p = chunk.payload
        // The header counts records for this type, which gives the record size away.
        let unit = chunk.size > 0 && p.count % chunk.size == 0 ? p.count / chunk.size : 0
        let size = unit == 4 || unit == 8 ? unit : (p.count % 8 == 0 ? 8 : 4)
        let count = p.count / size
        var minutes: [ActivityMinute] = []
        var written = 0
        for i in 0..<count {
            let record = p[i * size..<(i + 1) * size]
            // Minutes the strap hasn't written yet. Stop before them, so the next sync asks for them again.
            if record.allSatisfy({ $0 == 0xFF }) { continue }
            written = i + 1
            let b = Bytes(record)
            // The low nibble is the mode: 3 not worn, 6 charging.
            let mode = b[0] & 0x0F
            minutes.append(ActivityMinute(
                time: chunk.headerTime + i * 60, isWorn: mode != 3 && mode != 6,
                intensity: Int(b[1]), steps: Int(b[2]), heartRate: HeartRate.valid(Int(b[3]))
            ))
        }
        return (.activity(minutes), written == 0 ? nil : chunk.headerTime + written * 60)
    }

    // MARK: - Sleep

    private static let sleepRecordSize = 594

    private static func sleep(_ p: Bytes, _ timeZone: TimeZone) throws -> (HistoryBatch, next: Int?) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var records: [SleepRecord] = []
        var latest: Int?
        for at in stride(from: 0, through: p.count - sleepRecordSize, by: sleepRecordSize) {
            var r = ByteReader(p, at: at)
            let time = try r.u32()
            latest = max(latest ?? 0, time)
            let belongs = try r.u32()
            let version = try r.u8()
            let hasMain = try r.u8() == 1
            let mainStart = try r.i16()
            let mainEnd = try r.i16() + (version == 0 ? 1 : 0)
            _ = try r.bytes(2 + 2 + 3 + 1)
            let score = try r.u8()
            _ = try r.bytes(1 + 60)
            let mainCount = min(max(try r.i8(), 0), 50)
            _ = try r.u8()

            let day = Int(calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(belongs + 7200))).timeIntervalSince1970)
            // Times are minutes from the midnight before `day`; a stage's stop minute is included in it.
            func segments(_ slots: Int, used: Int) throws -> [SleepSegment] {
                var out: [SleepSegment] = []
                for slot in 0..<slots {
                    let (start, stop, code) = (try r.i16(), try r.i16(), try r.u8())
                    guard slot < used, let kind = StageKind(code: code), stop >= start else { continue }
                    out.append(SleepSegment(
                        start: day + (start - 1440) * 60, end: day + (stop + 1 - 1440) * 60, kind: kind
                    ))
                }
                return out
            }
            var main = try segments(50, used: hasMain ? mainCount : 0)
            let naps = try segments(50, used: 50)
            if main.isEmpty, hasMain, mainEnd > mainStart {
                // A night the strap timed but didn't stage.
                main = [SleepSegment(start: day + (mainStart - 1440) * 60, end: day + (mainEnd - 1440) * 60, kind: .light)]
            }
            let span = main.first.map { $0.start..<max($0.end, main.last!.end) }
            records.append(SleepRecord(
                day: day, main: main,
                // A broken night can be reported as a nap too; the main sleep wins.
                naps: naps.filter { nap in span.map { nap.end <= $0.lowerBound || nap.start >= $0.upperBound } ?? true },
                strapScore: hasMain && (1...100).contains(score) ? score : nil
            ))
        }
        return (.sleep(records), latest.map { $0 + 1 })
    }

    // MARK: - Workouts

    /// `u16 0x8000`, then a protobuf `SportSummaryMessage`.
    private static func workoutSummary(_ p: Bytes, headerTime: Int) throws -> WorkoutRecord {
        var r = ByteReader(p)
        guard try r.u16() == 0x8000 else { throw ParseError(reason: "unsupported workout format") }
        let message = try ProtoMessage(r.rest())
        guard let sport = message.message(3)?.int(1) else { throw ParseError(reason: "workout without a sport") }
        let times = message.message(7), heart = message.message(19)
        func rate(_ field: Int) -> Int? { heart?.int(field).flatMap(HeartRate.valid) }
        return WorkoutRecord(
            start: message.message(2)?.int(1) ?? headerTime, sportCode: sport,
            duration: times?.int(2) ?? times?.int(1) ?? 0, calories: message.message(16)?.int(1),
            averageHeartRate: rate(1), maxHeartRate: rate(2), strapLoad: message.message(21)?.int(6), heartRate: []
        )
    }

    /// Tag-length-value nodes. Tag 1 sets a base time in ms; tag 8 is `offset(u16 ms) bpm`.
    static func workoutHeartRate(_ p: Bytes) throws -> [Reading] {
        var r = ByteReader(p)
        var base: Int?
        var readings: [Reading] = []
        while r.remaining > 0 {
            var tag = try r.u8()
            if tag & 0x1F == 0x1F {
                var shift = 8
                while true {
                    let byte = try r.u8()
                    if shift < 32 { tag |= (byte & 0x7F) << shift }
                    shift += 8
                    if byte < 0x80 { break }
                }
            } else {
                tag &= 0x1F
            }
            var length = try r.u8()
            if length & 0x80 != 0 {
                guard length & 0x7F <= 3 else { throw ParseError(reason: "bad workout node") }
                length = try (0..<(length & 0x7F)).reduce(0) { sum, _ in sum << 8 | (try r.u8()) }
            }
            var node = ByteReader(try r.bytes(length))
            if tag == 1, length >= 12 {
                _ = try node.u32()
                let low = try node.u32(), high = try node.u32()
                base = high < 1 << 16 ? high << 32 | low : nil
            } else if tag == 8, length >= 3, let base {
                let offset = try node.u16()
                if let bpm = HeartRate.valid(try node.u8()) {
                    readings.append(Reading(time: (base + offset) / 1000, value: Double(bpm)))
                }
            }
        }
        return readings
    }
}

/// The few protobuf features the workout summary needs. Unknown fields are skipped.
struct ProtoMessage {
    private var ints: [Int: Int] = [:]
    private var blobs: [Int: Bytes] = [:]

    init(_ data: Bytes) throws {
        var r = ByteReader(data)
        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: UInt64(0), to: 70, by: 7) {
                let byte = UInt64(try r.u8())
                value |= (byte & 0x7F) << shift
                if byte < 0x80 { return value }
            }
            throw ParseError(reason: "bad varint")
        }
        while r.remaining > 0 {
            let key = try varint()
            let field = Int(truncatingIfNeeded: key >> 3)
            switch key & 7 {
            case 0: ints[field] = Int(truncatingIfNeeded: try varint())
            case 1: _ = try r.bytes(8)
            case 2: blobs[field] = try r.bytes(Int(truncatingIfNeeded: try varint()))
            case 5: _ = try r.bytes(4)
            default: throw ParseError(reason: "bad wire type")
            }
        }
    }

    func int(_ field: Int) -> Int? { ints[field] }
    func message(_ field: Int) -> ProtoMessage? { blobs[field].flatMap { try? ProtoMessage($0) } }
}
