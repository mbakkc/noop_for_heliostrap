/// The strap's v2 "channel": messages addressed to a 16-bit endpoint, cut into chunks.
enum ChunkFlag {
    static let first = 0x01, last = 0x02, needsAck = 0x04, encrypted = 0x08
}

enum AckStatus {
    static let success = 1, sessionMismatch = 2, packetLost = 3, badFormat = 4, unknownEndpoint = 5
}

private let dataPacket = 0x03
private let ackPacket = 0x04
private let firstHeaderSize = 11
private let nextHeaderSize = 5

/// - Parameters:
///   - body: the bytes to send, already encrypted when `encrypted` is set.
///   - plainLength: always the plaintext size, which is what the header carries.
///   - mtu: the most bytes one write may carry.
func makeChunks(
    endpoint: Int, messageID: Int, body: Bytes, plainLength: Int, encrypted: Bool, mtu: Int, wantsAck: Bool
) -> [Bytes] {
    precondition(mtu > firstHeaderSize)
    var chunks: [Bytes] = []
    var offset = 0
    repeat {
        let isFirst = chunks.isEmpty
        let size = min(mtu - (isFirst ? firstHeaderSize : nextHeaderSize), body.count - offset)
        let isLast = offset + size == body.count
        var flags = 0
        if isFirst { flags |= ChunkFlag.first }
        if isLast { flags |= ChunkFlag.last }
        if encrypted { flags |= ChunkFlag.encrypted }
        // The strap expects an ACK request on every 16th chunk of a long message.
        if (isLast && wantsAck) || (chunks.count + 1) % 16 == 0 { flags |= ChunkFlag.needsAck }
        var w = ByteWriter()
        w.u8(dataPacket)
        w.u8(flags)
        w.u8(0)
        w.u8(messageID)
        w.u8(chunks.count)
        if isFirst {
            w.u32(plainLength)
            w.u16(endpoint)
        }
        w.append(Bytes(body[offset..<offset + size]))
        chunks.append(w.bytes)
        offset += size
    } while offset < body.count
    return chunks
}

struct StrapAck: Equatable {
    let messageID: Int, status: Int, chunkIndex: Int

    init(messageID: Int, status: Int, chunkIndex: Int) {
        self.messageID = messageID
        self.status = status
        self.chunkIndex = chunkIndex
    }

    init?(packet p: Bytes) {
        guard p.count >= 5, Int(p[0]) == ackPacket, p[1] == 0 else { return nil }
        self.init(messageID: Int(p[2]), status: Int(p[3]), chunkIndex: Int(p[4]))
    }

    var bytes: Bytes { [ackPacket, 0, messageID, status, chunkIndex].map { UInt8(truncatingIfNeeded: $0) } }
}

/// One complete incoming message. `body` is still encrypted when `isEncrypted` is set.
struct RawMessage: Equatable {
    let endpoint: Int, messageID: Int, length: Int, isEncrypted: Bool, body: Bytes
}

/// Puts the strap's chunks back together. An error drops the message in progress.
struct Reassembler {
    private struct Partial {
        let endpoint: Int, messageID: Int, length: Int
        var isEncrypted: Bool, lastIndex: Int, body: Bytes

        var expectedSize: Int { isEncrypted ? ChannelCipher.encryptedSize(length) : length }
    }

    /// Nothing the strap sends over the channel comes near this; a larger claim is a corrupt header.
    static let maxLength = 1 << 20
    private var partial: Partial?

    /// Returns the ACK to write back, if any, and the message when `packet` completed one.
    mutating func accept(_ packet: Bytes, isKnown: (Int) -> Bool) -> (ack: StrapAck?, message: RawMessage?) {
        guard packet.count >= nextHeaderSize, Int(packet[0]) == dataPacket, packet[2] == 0 else { return (nil, nil) }
        let flags = Int(packet[1]), id = Int(packet[3]), index = Int(packet[4])

        func fail(_ status: Int) -> (StrapAck?, RawMessage?) {
            partial = nil
            return (StrapAck(messageID: id, status: status, chunkIndex: index), nil)
        }

        if flags & ChunkFlag.first != 0 {
            var r = ByteReader(packet, at: nextHeaderSize)
            guard let length = try? r.u32(), let endpoint = try? r.u16(), length <= Self.maxLength else {
                return fail(AckStatus.badFormat)
            }
            guard isKnown(endpoint) else { return fail(AckStatus.unknownEndpoint) }
            partial = Partial(
                endpoint: endpoint, messageID: id, length: length,
                isEncrypted: flags & ChunkFlag.encrypted != 0, lastIndex: index, body: r.rest()
            )
        } else {
            // A continuation of something we never saw the start of.
            guard var p = partial else { return (nil, nil) }
            guard p.messageID == id else { return fail(AckStatus.sessionMismatch) }
            guard index == (p.lastIndex + 1) & 0xFF else { return fail(AckStatus.packetLost) }
            p.lastIndex = index
            p.body += packet[nextHeaderSize...]
            if flags & ChunkFlag.encrypted != 0 { p.isEncrypted = true }
            partial = p
        }

        guard let p = partial, p.body.count <= p.expectedSize else { return fail(AckStatus.badFormat) }
        let ack = flags & ChunkFlag.needsAck != 0
            ? StrapAck(messageID: id, status: AckStatus.success, chunkIndex: index) : nil
        guard flags & ChunkFlag.last != 0 else { return (ack, nil) }
        guard p.body.count == p.expectedSize else { return fail(AckStatus.badFormat) }
        partial = nil
        return (ack, RawMessage(
            endpoint: p.endpoint, messageID: id, length: p.length, isEncrypted: p.isEncrypted, body: p.body
        ))
    }
}
