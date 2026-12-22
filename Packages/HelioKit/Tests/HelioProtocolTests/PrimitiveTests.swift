import XCTest
@testable import HelioProtocol

/// Expected values come from OpenSSL and zlib, not from this package.
final class PrimitiveTests: XCTestCase {
    private func scalar(_ hex: String) -> B163.Element { B163.Element(littleEndian: Bytes(hex: hex)!) }

    private let phonePublic = "74834d0929b78079b463e2197359c10d21d8473b03000000c1893c6c923056cbfb6dfda8589083c75fad6c2103000000"
    private let strapPublic = "b6a39b737ce773236704bdc4e9e8d7fe614b782b040000006dc9c645f5929a4fedacad1ee0e0f515d3a1ebbb02000000"

    func testECDHMatchesOpenSSL() {
        let phone = B163.KeyPair(privateKey: scalar("b47f8687156023d2ea84db46a21ab2b57e18e08b01000000"))
        let strap = B163.KeyPair(privateKey: scalar("b1cd4b30a92c6313eb8695c35a40419357e0512201000000"))
        XCTAssertEqual(phone.publicKey.hex, phonePublic)
        XCTAssertEqual(strap.publicKey.hex, strapPublic)
        let shared = "f9dc98a02b8baf67afd6001954e90c7e7082241e00000000"
        XCTAssertEqual(B163.sharedSecret(privateKey: phone.privateKey, peerPublicKey: strap.publicKey)?.hex, shared)
        XCTAssertEqual(B163.sharedSecret(privateKey: strap.privateKey, peerPublicKey: phone.publicKey)?.hex, shared)
    }

    func testGeneratorHasTheRightOrder() {
        XCTAssertTrue(B163.isOnCurve(B163.generator))
        XCTAssertTrue(B163.multiply(B163.order, B163.generator).isInfinity)
    }

    func testRandomKeysAgreeAndBadKeysAreRefused() {
        let a = B163.KeyPair.generate(), b = B163.KeyPair.generate()
        XCTAssertNotEqual(a.publicKey, b.publicKey)
        XCTAssertEqual(
            B163.sharedSecret(privateKey: a.privateKey, peerPublicKey: b.publicKey),
            B163.sharedSecret(privateKey: b.privateKey, peerPublicKey: a.publicKey)
        )
        var offCurve = b.publicKey
        offCurve[0] ^= 1
        XCTAssertNil(B163.sharedSecret(privateKey: a.privateKey, peerPublicKey: offCurve))
        XCTAssertNil(B163.sharedSecret(privateKey: a.privateKey, peerPublicKey: Bytes(repeating: 0, count: 48)))
    }

    func testAES() {
        let key = Bytes(0..<16), plain = Bytes(100..<132)
        let cipher = AES128.encrypt(plain, key: key)
        XCTAssertEqual(cipher.hex, "9ebf6e9cbd1cee780d07158891e5849b4e40a17801d7e109e9de9ea87b6f65e9")
        XCTAssertEqual(AES128.decrypt(cipher, key: key), plain)
        // FIPS-197 appendix C.1.
        XCTAssertEqual(
            AES128.encrypt(Bytes(hex: "00112233445566778899aabbccddeeff")!, key: key).hex,
            "69c4e0d86a7b0430d8cdb78070b4c55a"
        )
    }

    func testCRC32() { XCTAssertEqual(CRC32.of("123456789".utf8), 0xCBF4_3926) }

    func testInflate() throws {
        XCTAssertEqual(
            try Inflate.zlib(Bytes(hex: "78dacb48cdc9cc57c8402701677f08a5")!), Bytes("helio helio helio helio".utf8)
        )
        XCTAssertEqual(
            try Inflate.zlib(Bytes(hex: "7801011400ebff000102030405060708090a0b0c0d0e0f10111213054600bf")!), Bytes(0..<20)
        )
    }

    func testInflateWithDynamicTables() throws {
        let plain = try Inflate.zlib(Bytes(hex: Self.dynamicBlock)!)
        XCTAssertEqual(plain.count, 400)
        XCTAssertEqual(CRC32.of(plain), 0x395BED0E)
    }

    private static let dynamicBlock = """
        78da0dccd96ed3401480e133cb99338b67f11abb49ed2671709aa46954845a9545024185b84044a08a5bdeff25c8ed2f7d3f\
        df2cd0bb7a6030ba05b80e9f8f00f1d1480be83ca2cc148ca992ff26aebbf6d1ae1bca779b90030e56c4b6312ef4c17880f6\
        9c5be17f5dc709c3873c53f113f4abfdd53224c7b64906af752c8b0c50e4d3cdb0c4b161000be4a5662208d5669481b1921f\
        832c9600a2136d13e58f216065732a197dbda5899ee6166107abcf496cbfb7c168d938c96bf2747b07925efb4b18dfe9ddcc\
        ffc18e89935c14a3d16a5b7cdcf3c4816d87b52e7b9390a9437a9ba97e0d0de37bc0bf960b9cf39379b95798f11ae04c8523\
        767af9c665f933ce6a8c74516757574f86883607d2312f109025c62a35f849f881bd17d7bf57c4c3833a8813d0f1e67e9ccf\
        84135d83eccb32c63799d508954d4c738e6b6b2f87e82b37bb42efd1a6ff22201d99
        """

    func testInflateRefusesDamage() {
        let good = Bytes(hex: "78dacb48cdc9cc57c8402701677f08a5")!
        for length in 0..<good.count { XCTAssertThrowsError(try Inflate.zlib(Bytes(good[..<length]))) }
        for i in good.indices {
            var bad = good
            bad[i] ^= 0xFF
            XCTAssertThrowsError(try Inflate.zlib(bad))
        }
        XCTAssertThrowsError(try Inflate.zlib(good, limit: 10)) { XCTAssertEqual($0 as? Inflate.Failure, .tooLarge) }
    }

    func testCipherRoundTripAndTampering() throws {
        let secret = Bytes(1...24), key = Bytes(hex: "000102030405060708090a0b0c0d0e0f")!
        var phone = ChannelCipher(sharedSecret: secret, authKey: key)
        // The strap's view: our send counter is its receive counter.
        var strap = ChannelCipher(sharedSecret: Bytes(secret[4..<8] + secret[0..<4] + secret[8...]), authKey: key)
        for (id, size) in [0, 1, 7, 8, 9, 40].enumerated() {
            let payload = Bytes(repeating: 0xAB, count: size)
            let body = phone.encrypt(payload, messageID: id)
            XCTAssertEqual(body.count, ChannelCipher.encryptedSize(size))
            XCTAssertThrowsError(try strap.decrypt(body, messageID: id + 1, length: size))
            XCTAssertEqual(try strap.decrypt(body, messageID: id, length: size), payload)
        }
        let old = phone.encrypt([1], messageID: 0)
        let new = phone.encrypt([2], messageID: 1)
        XCTAssertEqual(try strap.decrypt(new, messageID: 1, length: 1), [2])
        XCTAssertThrowsError(try strap.decrypt(old, messageID: 0, length: 1)) {
            XCTAssertEqual($0 as? ChannelCipher.Failure, .replayed)
        }
    }

    func testAuthKeyParsing() {
        XCTAssertNotNil(AuthKey("0x000102030405060708090A0B0C0D0E0F"))
        XCTAssertNotNil(AuthKey(" 00010203 04050607 08090a0b 0c0d0e0f\n"))
        XCTAssertNil(AuthKey("000102030405060708090a0b0c0d0e"))
        XCTAssertNil(AuthKey("zz0102030405060708090a0b0c0d0e0f"))
        XCTAssertNil(AuthKey(""))
    }
}

final class FramingTests: XCTestCase {
    func testSingleChunkMatchesTheDocumentedExample() {
        let chunks = makeChunks(endpoint: 0, messageID: 0, body: [3], plainLength: 1, encrypted: false, mtu: 20, wantsAck: true)
        XCTAssertEqual(chunks.map(\.hex), ["030700000001000000000003"])
    }

    func testChunksReassembleAtAnySize() {
        for size in [0, 1, 9, 10, 52, 600] {
            let body = (0..<size).map { UInt8($0 & 0xFF) }
            for mtu in [20, 100, 244] {
                var reassembler = Reassembler()
                let chunks = makeChunks(
                    endpoint: 0x4B, messageID: 9, body: body, plainLength: size, encrypted: false, mtu: mtu, wantsAck: true
                )
                XCTAssertTrue(chunks.allSatisfy { $0.count <= mtu })
                for (i, chunk) in chunks.enumerated() {
                    let (ack, message) = reassembler.accept(chunk) { $0 == 0x4B }
                    if i == chunks.count - 1 {
                        XCTAssertEqual(message?.body, body)
                        XCTAssertEqual(ack, StrapAck(messageID: 9, status: 1, chunkIndex: i & 0xFF))
                    } else {
                        XCTAssertNil(message)
                    }
                }
            }
        }
    }

    func testDamageIsReported() {
        let chunks = makeChunks(
            endpoint: 1, messageID: 5, body: Bytes(repeating: 1, count: 60), plainLength: 60,
            encrypted: false, mtu: 20, wantsAck: true
        )
        var r = Reassembler()
        _ = r.accept(chunks[0]) { _ in true }
        XCTAssertEqual(r.accept(chunks[2]) { _ in true }.ack?.status, AckStatus.packetLost)
        // The rest of the abandoned message is ignored.
        XCTAssertNil(r.accept(chunks[3]) { _ in true }.ack)
        XCTAssertEqual(r.accept(chunks[0]) { _ in false }.ack?.status, AckStatus.unknownEndpoint)

        var generator = SystemRandomNumberGenerator()
        for _ in 0..<5000 {
            // Garbage must never crash.
            let junk = [3] + (0..<Int.random(in: 0...30)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            _ = r.accept(junk) { _ in true }
        }
    }
}
