/// AES-128 in ECB mode without padding: the only cipher the strap's channel uses.
///
/// CryptoKit has no ECB and CommonCrypto isn't available to `swift test` on Linux, so this is the plain
/// FIPS-197 algorithm. Messages are tens of bytes, so speed doesn't matter. ECB is the strap's choice, not
/// ours: don't reuse this for anything else.
enum AES128 {
    static func encrypt(_ data: Bytes, key: Bytes) -> Bytes { ecb(data, key: key, encryptBlock) }
    static func decrypt(_ data: Bytes, key: Bytes) -> Bytes { ecb(data, key: key, decryptBlock) }

    private static func ecb(_ data: Bytes, key: Bytes, _ block: (inout Bytes, [Bytes]) -> Void) -> Bytes {
        precondition(key.count == 16 && data.count % 16 == 0)
        let roundKeys = expand(key)
        var out = Bytes()
        out.reserveCapacity(data.count)
        for start in stride(from: 0, to: data.count, by: 16) {
            var state = Bytes(data[start..<start + 16])
            block(&state, roundKeys)
            out += state
        }
        return out
    }

    // MARK: - Tables, derived rather than typed in

    private static func xtime(_ x: UInt8) -> UInt8 { (x << 1) ^ (x & 0x80 != 0 ? 0x1B : 0) }

    private static func gmul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var (a, b, product) = (a, b, UInt8(0))
        while b != 0 {
            if b & 1 == 1 { product ^= a }
            a = xtime(a)
            b >>= 1
        }
        return product
    }

    private static let sbox: Bytes = (0..<256).map { value in
        let x = UInt8(value)
        // x^254 is the multiplicative inverse in GF(2^8), and maps 0 to 0.
        var inverse: UInt8 = 1
        for _ in 0..<254 { inverse = gmul(inverse, x) }
        if x == 0 { inverse = 0 }
        func rotl(_ v: UInt8, _ n: UInt8) -> UInt8 { v << n | v >> (8 - n) }
        return inverse ^ rotl(inverse, 1) ^ rotl(inverse, 2) ^ rotl(inverse, 3) ^ rotl(inverse, 4) ^ 0x63
    }

    private static let inverseSbox: Bytes = {
        var table = Bytes(repeating: 0, count: 256)
        for (i, s) in sbox.enumerated() { table[Int(s)] = UInt8(i) }
        return table
    }()

    private static func expand(_ key: Bytes) -> [Bytes] {
        var words = stride(from: 0, to: 16, by: 4).map { Bytes(key[$0..<$0 + 4]) }
        var rcon: UInt8 = 1
        for i in 4..<44 {
            var word = words[i - 1]
            if i % 4 == 0 {
                word = [word[1], word[2], word[3], word[0]].map { sbox[Int($0)] }
                word[0] ^= rcon
                rcon = xtime(rcon)
            }
            words.append((0..<4).map { words[i - 4][$0] ^ word[$0] })
        }
        return stride(from: 0, to: 44, by: 4).map { Bytes(words[$0..<$0 + 4].joined()) }
    }

    // MARK: - Rounds. State is column-major, as in the standard.

    private static func addKey(_ s: inout Bytes, _ k: Bytes) { for i in 0..<16 { s[i] ^= k[i] } }

    private static func shiftRows(_ s: inout Bytes, by direction: Int) {
        let old = s
        for row in 1..<4 {
            for column in 0..<4 { s[row + 4 * column] = old[row + 4 * ((column + direction * row + 4) % 4)] }
        }
    }

    private static func mixColumns(_ s: inout Bytes, _ m: Bytes) {
        for c in stride(from: 0, to: 16, by: 4) {
            let column = Bytes(s[c..<c + 4])
            for row in 0..<4 {
                s[c + row] = (0..<4).reduce(0) { $0 ^ gmul(column[$1], m[($1 - row + 4) % 4]) }
            }
        }
    }

    private static func encryptBlock(_ s: inout Bytes, _ keys: [Bytes]) {
        addKey(&s, keys[0])
        for round in 1...10 {
            for i in 0..<16 { s[i] = sbox[Int(s[i])] }
            shiftRows(&s, by: 1)
            if round < 10 { mixColumns(&s, [2, 3, 1, 1]) }
            addKey(&s, keys[round])
        }
    }

    private static func decryptBlock(_ s: inout Bytes, _ keys: [Bytes]) {
        addKey(&s, keys[10])
        for round in (0..<10).reversed() {
            shiftRows(&s, by: -1)
            for i in 0..<16 { s[i] = inverseSbox[Int(s[i])] }
            addKey(&s, keys[round])
            if round > 0 { mixColumns(&s, [14, 11, 13, 9]) }
        }
    }
}
