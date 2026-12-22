/// Per-connection encryption, derived from the ECDH shared secret and the 16-byte auth key.
struct ChannelCipher {
    enum Failure: Error, Equatable { case badLength, badChecksum, replayed }

    private static let counterModulus = 0xFFFF_FFFF
    private static let replayWindow = 100_000

    let sessionKey: Bytes
    private(set) var sendCounter: Int
    private(set) var receiveCounter: Int

    init(sharedSecret: Bytes, authKey: Bytes) {
        precondition(sharedSecret.count >= 24 && authKey.count == 16)
        sessionKey = (0..<16).map { sharedSecret[8 + $0] ^ authKey[$0] }
        func counter(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(sharedSecret[at + $1]) << (8 * $1) } }
        sendCounter = counter(0)
        receiveCounter = counter(4)
    }

    static func encryptedSize(_ plainLength: Int) -> Int { (plainLength + 8 + 15) / 16 * 16 }

    private func messageKey(_ messageID: Int) -> Bytes { sessionKey.map { $0 ^ UInt8(truncatingIfNeeded: messageID) } }

    /// `payload ‖ counter ‖ crc32`, zero-padded, under the session key XORed with the message id.
    mutating func encrypt(_ payload: Bytes, messageID: Int) -> Bytes {
        var plain = ByteWriter()
        plain.append(payload)
        plain.u32(sendCounter)
        plain.u32(Int(CRC32.of(plain.bytes)))
        let padding = Self.encryptedSize(payload.count) - plain.bytes.count
        sendCounter = (sendCounter + 1) % Self.counterModulus
        return AES128.encrypt(plain.bytes + Bytes(repeating: 0, count: padding), key: messageKey(messageID))
    }

    mutating func decrypt(_ cipher: Bytes, messageID: Int, length: Int) throws -> Bytes {
        guard length >= 0, cipher.count == Self.encryptedSize(length) else { throw Failure.badLength }
        let plain = AES128.decrypt(cipher, key: messageKey(messageID))
        var trailer = ByteReader(plain, at: length)
        let counter = try trailer.u32()
        guard try trailer.u32() == Int(CRC32.of(plain[..<(length + 4)])) else { throw Failure.badChecksum }
        let advance = (counter - receiveCounter + Self.counterModulus) % Self.counterModulus
        guard advance <= Self.replayWindow else { throw Failure.replayed }
        receiveCounter = counter
        return Bytes(plain[..<length])
    }
}
