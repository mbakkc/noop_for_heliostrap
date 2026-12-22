import Foundation

/// Local wall-clock time plus its UTC offset in quarter hours: how the strap writes dates.
struct StrapTime: Equatable {
    var year, month, day, hour, minute, second, quarterOffset: Int

    /// - Parameter epoch: seconds since 1970 UTC.
    init(epoch: Int, timeZone: TimeZone) {
        quarterOffset = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(epoch))) / 900
        let local = epoch + quarterOffset * 900
        let days = Int((Double(local) / 86_400).rounded(.down))
        let seconds = local - days * 86_400
        (year, month, day) = Self.civil(fromDays: days)
        (hour, minute, second) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    init(_ r: inout ByteReader) throws {
        (year, month, day) = (try r.u16(), try r.u8(), try r.u8())
        (hour, minute, second, quarterOffset) = (try r.u8(), try r.u8(), try r.u8(), try r.i8())
    }

    var epoch: Int {
        Self.days(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second - quarterOffset * 900
    }

    var bytes: Bytes {
        var w = ByteWriter()
        w.u16(year)
        [month, day, hour, minute, second, quarterOffset].forEach { w.u8($0) }
        return w.bytes
    }

    /// Sets the strap's clock: `05 y(2) mo d h mi s weekday ms/4 dst offset`.
    static func setClock(_ date: Date, timeZone: TimeZone) -> Bytes {
        let t = StrapTime(epoch: Int(date.timeIntervalSince1970), timeZone: timeZone)
        var w = ByteWriter()
        w.u8(0x05)
        w.u16(t.year)
        [t.month, t.day, t.hour, t.minute, t.second].forEach { w.u8($0) }
        // 1970-01-01 was a Thursday; the strap counts from Sunday = 0.
        w.u8((days(t.year, t.month, t.day) + 4) % 7)
        w.u8(0)
        w.u8(timeZone.isDaylightSavingTime(for: date) ? 0x08 : 0)
        w.u8(t.quarterOffset)
        return w.bytes
    }

    // Proleptic Gregorian day arithmetic (Howard Hinnant's algorithms), counted from 1970-01-01.

    private static func days(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    private static func civil(fromDays days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let m = (5 * dayOfYear + 2) / 153
        let month = m + (m < 10 ? 3 : -9)
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * m + 2) / 5 + 1)
    }
}
