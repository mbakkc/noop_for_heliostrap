/// ECDH on NIST B-163 (sect163r2), the curve the strap's handshake uses. CryptoKit has no binary curves.
///
/// Field GF(2^163), f(x) = x^163 + x^7 + x^6 + x^3 + 1; curve y² + xy = x³ + x² + b.
/// On the wire, scalars and coordinates are 24 bytes little-endian; a public key is X ‖ Y.
/// One key pair and one shared secret are computed per connection, so this favours clarity over speed.
enum B163 {
    static let scalarSize = 24
    static let publicKeySize = 48

    /// A polynomial over GF(2), or a 163-bit integer, in three little-endian limbs.
    struct Element: Equatable {
        var a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0

        static let zero = Element()
        static let one = Element(a: 1)
        var isZero: Bool { a | b | c == 0 }

        static func ^ (l: Element, r: Element) -> Element { Element(a: l.a ^ r.a, b: l.b ^ r.b, c: l.c ^ r.c) }

        var bitWidth: Int {
            if c != 0 { return 192 - c.leadingZeroBitCount }
            if b != 0 { return 128 - b.leadingZeroBitCount }
            return 64 - a.leadingZeroBitCount
        }

        func bit(_ i: Int) -> Bool { ((i < 64 ? a : i < 128 ? b : c) >> UInt64(i % 64)) & 1 == 1 }

        func shifted(_ n: Int) -> Element {
            var e = self
            var n = n
            while n >= 64 { e = Element(a: 0, b: e.a, c: e.b); n -= 64 }
            guard n > 0 else { return e }
            let s = UInt64(n)
            return Element(a: e.a << s, b: e.b << s | e.a >> (64 - s), c: e.c << s | e.b >> (64 - s))
        }

        static func < (l: Element, r: Element) -> Bool { (l.c, l.b, l.a) < (r.c, r.b, r.a) }

        init(a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0) { (self.a, self.b, self.c) = (a, b, c) }

        init(littleEndian bytes: Bytes) {
            precondition(bytes.count == 24)
            func limb(_ at: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(bytes[at + $1]) << UInt64(8 * $1) } }
            self.init(a: limb(0), b: limb(8), c: limb(16))
        }

        var littleEndian: Bytes {
            [a, b, c].flatMap { limb in (0..<8).map { UInt8(truncatingIfNeeded: limb >> UInt64(8 * $0)) } }
        }
    }

    struct Point: Equatable {
        var x: Element, y: Element
        /// The identity, kept out of band; (0, 0) is not on the curve because b ≠ 0.
        static let infinity = Point(x: .zero, y: .zero)
        var isInfinity: Bool { x.isZero && y.isZero }
    }

    static let modulus = Element(a: 0xC9, c: 1 << 35)
    static let curveB = Element(a: 0x512F_7874_4A32_05FD, b: 0xB8C9_53CA_1481_EB10, c: 0x2_0A60_1907)
    static let order = Element(a: 0x77E7_0C12_A423_4C33, b: 0x0000_0000_0002_92FE, c: 0x4_0000_0000)
    static let generator = Point(
        x: Element(a: 0xD499_4637_E834_3E36, b: 0x86A2_D57E_A099_1168, c: 0x3_F0EB_A162),
        y: Element(a: 0xB11C_5C0C_7973_24F1, b: 0x71A0_094F_A2CD_D545, c: 0xD51F_BC6C)
    )

    // MARK: - Field

    static func multiply(_ x: Element, _ y: Element) -> Element {
        var product = Element.zero
        var x = x
        for i in 0..<y.bitWidth {
            if y.bit(i) { product = product ^ x }
            x = x.shifted(1)
            if x.bit(163) { x = x ^ modulus }
        }
        return product
    }

    /// Extended Euclid over GF(2)[x]. `x` must not be zero.
    static func inverse(_ x: Element) -> Element {
        precondition(!x.isZero)
        var (u, v) = (x, modulus)
        var (g, h) = (Element.one, Element.zero)
        while u != .one {
            var shift = u.bitWidth - v.bitWidth
            if shift < 0 {
                swap(&u, &v)
                swap(&g, &h)
                shift = -shift
            }
            u = u ^ v.shifted(shift)
            g = g ^ h.shifted(shift)
        }
        return g
    }

    // MARK: - Curve

    static func isOnCurve(_ p: Point) -> Bool {
        guard p.x.bitWidth <= 163, p.y.bitWidth <= 163 else { return false }
        let xx = multiply(p.x, p.x)
        return multiply(p.y, p.y) ^ multiply(p.x, p.y) == multiply(xx, p.x) ^ xx ^ curveB
    }

    static func double(_ p: Point) -> Point {
        if p.isInfinity || p.x.isZero { return .infinity }
        let slope = p.x ^ multiply(p.y, inverse(p.x))
        let x = multiply(slope, slope) ^ slope ^ .one
        return Point(x: x, y: multiply(p.x, p.x) ^ multiply(slope ^ .one, x))
    }

    static func add(_ p: Point, _ q: Point) -> Point {
        if p.isInfinity { return q }
        if q.isInfinity { return p }
        if p.x == q.x { return p.y == q.y ? double(p) : .infinity }
        let slope = multiply(p.y ^ q.y, inverse(p.x ^ q.x))
        let x = multiply(slope, slope) ^ slope ^ p.x ^ q.x ^ .one
        return Point(x: x, y: multiply(slope, p.x ^ x) ^ x ^ p.y)
    }

    static func multiply(_ scalar: Element, _ point: Point) -> Point {
        var result = Point.infinity
        for i in (0..<scalar.bitWidth).reversed() {
            result = double(result)
            if scalar.bit(i) { result = add(result, point) }
        }
        return result
    }

    // MARK: - ECDH

    struct KeyPair {
        let privateKey: Element
        let publicKey: Bytes

        init(privateKey: Element) {
            self.privateKey = privateKey
            let p = B163.multiply(privateKey, generator)
            publicKey = p.x.littleEndian + p.y.littleEndian
        }

        static func generate() -> KeyPair {
            // SystemRandomNumberGenerator is the platform CSPRNG.
            var random = SystemRandomNumberGenerator()
            while true {
                let k = Element(a: random.next(), b: random.next(), c: random.next() & ((1 << 35) - 1))
                if !k.isZero, k < order { return KeyPair(privateKey: k) }
            }
        }
    }

    /// The X coordinate of `privateKey · peer`, or nil when the peer's key isn't a usable point.
    static func sharedSecret(privateKey: Element, peerPublicKey: Bytes) -> Bytes? {
        guard peerPublicKey.count == publicKeySize else { return nil }
        let peer = Point(
            x: Element(littleEndian: Bytes(peerPublicKey[..<24])),
            y: Element(littleEndian: Bytes(peerPublicKey[24...]))
        )
        // The cofactor is 2: x = 0 is the one point of small order.
        guard isOnCurve(peer), !peer.x.isZero else { return nil }
        let shared = multiply(privateKey, peer)
        return shared.isInfinity ? nil : shared.x.littleEndian
    }
}
