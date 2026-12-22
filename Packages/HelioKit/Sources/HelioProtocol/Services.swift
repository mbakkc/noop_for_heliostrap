import Foundation

/// Channel endpoints this app talks to. Firmware update (0x000C) is left out on purpose.
enum Endpoint {
    static let services = 0x0000
    static let alarms = 0x000F
    static let connection = 0x0015
    static let steps = 0x0016
    static let vibrate = 0x0018
    static let find = 0x001A
    static let openApp = 0x001D
    static let battery = 0x0029
    static let time = 0x0047
    static let heartRate = 0x0048
    static let history = 0x004B
    static let auth = 0x0082
}

/// The endpoints the strap offers, and whether each one insists on encryption.
struct ServiceList: Equatable {
    private(set) var needsEncryption: [Int: Bool] = [:]

    init() {}

    /// `04 count(u16) { endpoint u16, encrypted u8 }*`
    init(reply: Bytes) throws {
        var r = ByteReader(reply, at: 1)
        for _ in 0..<(try r.u16()) { needsEncryption[try r.u16()] = try r.u8() != 0 }
    }

    func has(_ endpoint: Int) -> Bool { needsEncryption[endpoint] != nil }
    func isEncrypted(_ endpoint: Int) -> Bool { needsEncryption[endpoint] == true }

    /// The strap's `05 op endpoint(u16) encrypted` notice that an endpoint came (1) or went (2).
    mutating func apply(change: Bytes) {
        guard change.count >= 4, change[0] == 0x05 else { return }
        let endpoint = Int(change[2]) | Int(change[3]) << 8
        if change[1] == 1 { needsEncryption[endpoint] = change.count > 4 && change[4] != 0 }
        if change[1] == 2 { needsEncryption[endpoint] = nil }
    }
}

public struct Battery: Equatable, Sendable {
    public let level: Int
    public let isCharging: Bool

    public init(level: Int, isCharging: Bool) {
        self.level = level
        self.isCharging = isCharging
    }

    /// A reply or push: `04|05 flags level [chargeState]`.
    init?(message m: Bytes) {
        guard m.count >= 3, m[0] == 0x04 || m[0] == 0x05, m[2] <= 100 else { return nil }
        level = Int(m[2])
        isCharging = m[1] & 0x01 != 0 && m.count > 3 && (1...2).contains(m[3])
    }
}

public struct StepTotals: Equatable, Sendable {
    public let steps: Int
    public let meters: Int?
    public let calories: Int?

    /// A query reply (`04 01 record`) or a push (`07 record`). The totals run from local midnight.
    init?(message m: Bytes) {
        guard m.count >= 6 else { return nil }
        var r: ByteReader
        switch m[0] {
        case 0x04 where m[1] == 0x01: r = ByteReader(m, at: 2)
        case 0x07: r = ByteReader(m, at: 1)
        default: return nil
        }
        guard let flags = try? r.u8(), let steps = try? r.u32() else { return nil }
        if flags & 0x01 != 0 { _ = try? r.u32() }
        if flags & 0x02 != 0 { _ = try? r.u32() }
        let hasDistance = flags & 0x0C == 0x0C && r.remaining >= 8
        self.steps = steps
        meters = hasDistance ? try? r.u32() : nil
        calories = hasDistance ? try? r.u32() : nil
    }
}

public enum HeartRate {
    public static let validRange = 30...220
    static func valid(_ raw: Int) -> Int? { validRange.contains(raw) ? raw : nil }

    /// The standard Bluetooth heart-rate measurement (0x2A37). Nil when the strap reports no skin contact.
    public static func parseMeasurement(_ value: [UInt8]) -> Int? {
        guard value.count >= 2 else { return nil }
        let flags = value[0]
        // Bit 2: contact detection supported. Bit 1: contact detected.
        if flags & 0x04 != 0, flags & 0x02 == 0 { return nil }
        if flags & 0x01 != 0 {
            guard value.count >= 3 else { return nil }
            return valid(Int(value[1]) | Int(value[2]) << 8)
        }
        return valid(Int(value[1]))
    }

    /// `05 bpm(u16)` on the heart-rate endpoint.
    static func parsePush(_ m: Bytes) -> Int? {
        guard m.count >= 3, m[0] == 0x05 else { return nil }
        return valid(Int(m[1]) | Int(m[2]) << 8)
    }
}

/// An alarm stored on the strap, which rings without the phone.
public struct StrapAlarm: Equatable, Hashable, Identifiable, Sendable {
    /// Monday is bit 0, Sunday bit 6. Zero rings once.
    public static let everyDay = 0x7F, weekdays = 0x1F, weekend = 0x60

    public var index: Int
    public var hour: Int
    public var minute: Int
    public var days: Int
    public var isEnabled: Bool
    /// Lets the strap ring a little early in lighter sleep.
    public var isSmart: Bool
    /// Fields we don't interpret, kept so that saving an alarm doesn't change them.
    var otherFlags = 0
    var source = 1
    var title = ""

    public var id: Int { index }

    public init(index: Int, hour: Int, minute: Int, days: Int, isEnabled: Bool = true, isSmart: Bool = false) {
        self.index = index
        self.hour = hour
        self.minute = minute
        self.days = days
        self.isEnabled = isEnabled
        self.isSmart = isSmart
    }
}

public struct AlarmSupport: Equatable, Sendable {
    public let maxCount: Int
    public let hasSmart: Bool
    let hasTitles: Bool
}

enum AlarmCodec {
    static let version: Bytes = [0x01]
    static let list: Bytes = [0x09]
    static func delete(_ index: Int) -> Bytes { [0x05, 1, UInt8(truncatingIfNeeded: index)] }

    /// `02 version maxCount hasTitles [workdays] [smart]`
    static func support(_ m: Bytes) -> AlarmSupport? {
        guard m.count >= 4, m[0] == 0x02 else { return nil }
        return AlarmSupport(
            maxCount: Int(m[2]), hasSmart: m[1] < 3 || (m.count > 5 && m[5] == 1), hasTitles: m[3] == 1
        )
    }

    /// `0A count { [title 0] flags index hour minute days(u32) source smartMinutes }*`
    static func alarms(_ m: Bytes, hasTitles: Bool) throws -> [StrapAlarm] {
        var r = ByteReader(m, at: 1)
        return try (0..<(try r.u8())).map { _ in
            var title = Bytes()
            if hasTitles {
                while true {
                    let byte = try r.u8()
                    if byte == 0 { break }
                    title.append(UInt8(byte))
                }
            }
            let flags = try r.u8()
            var alarm = StrapAlarm(
                index: try r.u8(), hour: try r.u8(), minute: try r.u8(), days: try r.u32() & 0xFF,
                isEnabled: flags & 0x04 != 0, isSmart: flags & 0x01 != 0
            )
            alarm.otherFlags = flags & ~0x05
            alarm.source = try r.u8()
            alarm.title = String(decoding: title, as: UTF8.self)
            _ = try r.u8()
            return alarm
        }
    }

    static func save(_ a: StrapAlarm, isNew: Bool, hasTitles: Bool) -> Bytes {
        var w = ByteWriter()
        w.u8(isNew ? 0x03 : 0x07)
        w.u8(1)
        if hasTitles {
            w.append(Bytes(a.title.utf8))
            w.u8(0)
        }
        w.u8(a.otherFlags | (a.isEnabled ? 0x04 : 0) | (a.isSmart ? 0x01 : 0))
        w.u8(a.index)
        w.u8(a.hour)
        w.u8(a.minute)
        w.u32(a.days)
        w.u8(a.source)
        w.u8(0)
        return w.bytes
    }
}

enum Vibration {
    /// `03 scene custom test pairs { on(u16) off(u16) }*`. `test` plays the pattern once; nothing is saved.
    static func play(_ milliseconds: [Int]) -> Bytes {
        let pattern = milliseconds.count % 2 == 0 ? milliseconds : milliseconds + [0]
        var w = ByteWriter()
        w.append([0x03, 0x00, 0x01, 0x01])
        w.u8(pattern.count / 2)
        pattern.forEach { w.u16(min(max($0, 0), 0xFFFF)) }
        return w.bytes
    }
}
