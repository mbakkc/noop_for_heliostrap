/// Zlib (RFC 1950/1951) decompression, for the history types the strap compresses.
///
/// Written out so the same code runs in the app and in tests on any platform. Output is capped, because the
/// input comes over the air.
enum Inflate {
    enum Failure: Error, Equatable { case badHeader, truncated, corrupt, tooLarge, badChecksum }

    static func zlib(_ input: Bytes, limit: Int = 8 << 20) throws -> Bytes {
        guard input.count >= 6, input[0] & 0x0F == 8, (Int(input[0]) << 8 | Int(input[1])) % 31 == 0,
              input[1] & 0x20 == 0 else { throw Failure.badHeader }
        var stream = BitStream(data: input, position: 2)
        var out = Bytes()
        var isLast = false
        while !isLast {
            isLast = try stream.bits(1) == 1
            switch try stream.bits(2) {
            case 0: try stored(&stream, &out, limit)
            case 1: try compressed(&stream, &out, limit, fixedLiterals, fixedDistances)
            case 2:
                let (literals, distances) = try dynamicTables(&stream)
                try compressed(&stream, &out, limit, literals, distances)
            default: throw Failure.corrupt
            }
        }
        stream.alignToByte()
        let expected = try (0..<4).reduce(UInt32(0)) { sum, _ in sum << 8 | UInt32(try stream.bits(8)) }
        guard adler32(out) == expected else { throw Failure.badChecksum }
        return out
    }

    private static func adler32(_ bytes: Bytes) -> UInt32 {
        var (a, b) = (UInt32(1), UInt32(0))
        for byte in bytes {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return b << 16 | a
    }

    private struct BitStream {
        let data: Bytes
        var position: Int
        private var buffer = 0
        private var available = 0

        init(data: Bytes, position: Int) {
            self.data = data
            self.position = position
        }

        mutating func bits(_ count: Int) throws -> Int {
            while available < count {
                guard position < data.count else { throw Failure.truncated }
                buffer |= Int(data[position]) << available
                position += 1
                available += 8
            }
            defer {
                buffer >>= count
                available -= count
            }
            return buffer & ((1 << count) - 1)
        }

        mutating func alignToByte() {
            buffer >>= available % 8
            available -= available % 8
        }
    }

    /// Canonical Huffman code: how many codes of each length, and the symbols in code order.
    private struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int] = []

        init(lengths: [Int]) {
            for length in lengths { counts[length] += 1 }
            counts[0] = 0
            for length in 1...15 { symbols += lengths.indices.filter { lengths[$0] == length } }
        }

        func decode(_ stream: inout BitStream) throws -> Int {
            var (code, first, index) = (0, 0, 0)
            for length in 1...15 {
                code |= try stream.bits(1)
                let count = counts[length]
                if code - first < count { return symbols[index + code - first] }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            throw Failure.corrupt
        }
    }

    private static let fixedLiterals = Huffman(
        lengths: (0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 }
    )
    private static let fixedDistances = Huffman(lengths: Array(repeating: 5, count: 30))

    private static let lengthBase = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]
    private static let lengthExtra = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
    ]
    private static let distanceBase = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097,
        6145, 8193, 12289, 16385, 24577,
    ]
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static func stored(_ stream: inout BitStream, _ out: inout Bytes, _ limit: Int) throws {
        stream.alignToByte()
        let length = try stream.bits(16)
        guard try stream.bits(16) == ~length & 0xFFFF else { throw Failure.corrupt }
        guard out.count + length <= limit else { throw Failure.tooLarge }
        for _ in 0..<length { out.append(UInt8(try stream.bits(8))) }
    }

    private static func dynamicTables(_ stream: inout BitStream) throws -> (Huffman, Huffman) {
        let literalCount = try stream.bits(5) + 257
        let distanceCount = try stream.bits(5) + 1
        let codeCount = try stream.bits(4) + 4
        var codeLengths = [Int](repeating: 0, count: 19)
        for i in 0..<codeCount { codeLengths[codeLengthOrder[i]] = try stream.bits(3) }
        let codes = Huffman(lengths: codeLengths)

        var lengths: [Int] = []
        let total = literalCount + distanceCount
        while lengths.count < total {
            let symbol = try codes.decode(&stream)
            switch symbol {
            case 0..<16: lengths.append(symbol)
            case 16:
                guard let last = lengths.last else { throw Failure.corrupt }
                lengths += Array(repeating: last, count: 3 + (try stream.bits(2)))
            case 17: lengths += Array(repeating: 0, count: 3 + (try stream.bits(3)))
            default: lengths += Array(repeating: 0, count: 11 + (try stream.bits(7)))
            }
        }
        guard lengths.count == total else { throw Failure.corrupt }
        return (Huffman(lengths: Array(lengths[..<literalCount])), Huffman(lengths: Array(lengths[literalCount...])))
    }

    private static func compressed(
        _ stream: inout BitStream, _ out: inout Bytes, _ limit: Int, _ literals: Huffman, _ distances: Huffman
    ) throws {
        while true {
            let symbol = try literals.decode(&stream)
            if symbol == 256 { return }
            if symbol < 256 {
                guard out.count < limit else { throw Failure.tooLarge }
                out.append(UInt8(symbol))
                continue
            }
            guard symbol - 257 < lengthBase.count else { throw Failure.corrupt }
            let length = lengthBase[symbol - 257] + (try stream.bits(lengthExtra[symbol - 257]))
            let code = try distances.decode(&stream)
            guard code < distanceBase.count else { throw Failure.corrupt }
            let distance = distanceBase[code] + (try stream.bits(max(0, code / 2 - 1)))
            guard distance <= out.count else { throw Failure.corrupt }
            guard out.count + length <= limit else { throw Failure.tooLarge }
            for _ in 0..<length { out.append(out[out.count - distance]) }
        }
    }
}
