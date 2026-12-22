import Foundation

public typealias Bytes = [UInt8]

public extension Array where Element == UInt8 {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    /// Parses hex, ignoring spaces, colons, dashes and a `0x` prefix. Nil when anything else is present.
    init?(hex: String) {
        var clean = hex.filter { !$0.isWhitespace && $0 != ":" && $0 != "-" }.lowercased()
        if clean.hasPrefix("0x") { clean.removeFirst(2) }
        let digits = clean.compactMap { $0.isASCII ? $0.hexDigitValue : nil }
        guard digits.count == clean.count, digits.count % 2 == 0 else { return nil }
        self = stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) }
    }
}

public struct TruncatedError: Error, Equatable {}

/// Bounds-checked little-endian reader. Everything the strap sends is untrusted input.
public struct ByteReader {
    public let data: Bytes
    public private(set) var position: Int

    public init(_ data: Bytes, at position: Int = 0) {
        self.data = data
        self.position = position
    }

    public var remaining: Int { max(0, data.count - position) }

    public mutating func bytes(_ count: Int) throws -> Bytes {
        guard count >= 0, count <= remaining else { throw TruncatedError() }
        defer { position += count }
        return Bytes(data[position..<position + count])
    }

    public mutating func u8() throws -> Int {
        guard remaining >= 1 else { throw TruncatedError() }
        defer { position += 1 }
        return Int(data[position])
    }

    public mutating func i8() throws -> Int { Int(Int8(truncatingIfNeeded: try u8())) }
    public mutating func u16() throws -> Int { try u8() | (try u8() << 8) }
    public mutating func i16() throws -> Int { Int(Int16(truncatingIfNeeded: try u16())) }
    public mutating func u32() throws -> Int { try u16() | (try u16() << 16) }

    public mutating func rest() -> Bytes {
        defer { position = data.count }
        return position < data.count ? Bytes(data[position...]) : []
    }
}

public struct ByteWriter {
    public private(set) var bytes: Bytes = []
    public init() {}

    public mutating func u8(_ value: Int) { bytes.append(UInt8(truncatingIfNeeded: value)) }
    public mutating func u16(_ value: Int) { u8(value); u8(value >> 8) }
    public mutating func u32(_ value: Int) { u16(value); u16(value >> 16) }
    public mutating func append(_ more: Bytes) { bytes += more }
}

public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    /// The IEEE / zlib polynomial.
    public static func of<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
        ~bytes.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
