import Foundation

/// The 16-byte secret the strap got when it was first paired with Zepp. It never leaves the phone.
public struct AuthKey: Equatable, Sendable {
    public let bytes: [UInt8]

    /// Accepts the 32 hex characters every key tool prints, with or without `0x`.
    public init?(_ text: String) {
        guard let bytes = Bytes(hex: text), bytes.count == 16 else { return nil }
        self.bytes = bytes
    }

    public var hex: String { bytes.hex }
}

public struct AuthError: Error, Equatable, LocalizedError {
    public let status: Int

    /// The strap refused the key itself, so trying again with the same key is pointless.
    public var isKeyRejected: Bool { [7, 0x25, 0x26].contains(status) }

    public var errorDescription: String? {
        switch status {
        case 5: return "The strap is recording a workout. Try again when it ends."
        case 7: return "The strap has no key stored: it was unpaired or reset. Pair it in Zepp again and get the new key."
        case 0x25, 0x26: return "The strap rejected this auth key. Check that it's the current key for this strap."
        case 0x81: return "The strap only allows pairing through Zepp first."
        default: return String(format: "The strap refused the connection (code 0x%02x).", status)
        }
    }
}

/// The handshake for a strap that already has a key: an ECDH exchange, then proof that we hold the key.
struct AuthHandshake {
    private let key: AuthKey
    private let pair: B163.KeyPair

    init(key: AuthKey, pair: B163.KeyPair = .generate()) {
        self.key = key
        self.pair = pair
    }

    var exchangeRequest: Bytes { [0x04, 0x02, 0x00, 0x02] + pair.publicKey }

    /// - Parameter reply: `status, challenge[16], strapPublicKey[48]`.
    func prove(reply: Bytes) throws -> (request: Bytes, cipher: ChannelCipher) {
        try Self.check(reply)
        var r = ByteReader(reply, at: 1)
        let challenge = try r.bytes(16)
        guard let shared = B163.sharedSecret(privateKey: pair.privateKey, peerPublicKey: try r.bytes(48)) else {
            throw AuthError(status: 0x28)
        }
        let cipher = ChannelCipher(sharedSecret: shared, authKey: key.bytes)
        let proof = AES128.encrypt(challenge, key: key.bytes) + AES128.encrypt(challenge, key: cipher.sessionKey)
        return ([0x05] + proof, cipher)
    }

    static func check(_ reply: Bytes) throws {
        guard reply.first == 1 else { throw AuthError(status: Int(reply.first ?? 0)) }
    }
}
