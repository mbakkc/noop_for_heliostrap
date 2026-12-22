import XCTest
@testable import HelioProtocol

/// A strap that speaks the protocol from the other side, down to encryption and chunking.
actor FakeStrap: StrapLink {
    var maxWriteLength: Int { 20 }

    private let key: Bytes
    private let pair = B163.KeyPair.generate()
    private let challenge = Bytes(repeating: 0x5A, count: 16)
    private var cipher: ChannelCipher?
    private var isSignedIn = false
    private var reassembler = Reassembler()
    private var nextID = 0
    private var openType: Int?
    private weak var session: StrapSession?

    /// Type code → batches, each served once the phone asks from at or before its time.
    var batches: [(type: Int, time: Int, payload: Bytes, size: Int, compressed: Bool)] = []
    var acks: [Int] = []
    var received: [(endpoint: Int, payload: Bytes, encrypted: Bool)] = []
    var damageNextTransfer = false
    var dropNextPacket = false
    var losesNextEncrypted = false
    var isSilent = false

    private let endpoints: [(Int, Bool)] = [
        (0x0000, false), (0x0015, false), (0x0016, false), (0x0018, true), (0x001D, false),
        (0x0029, false), (0x0047, false), (0x0048, false), (0x004B, false), (0x0082, false),
    ]

    init(key: String) { self.key = Bytes(hex: key)! }

    func attach(_ session: StrapSession) { self.session = session }
    func add(_ type: Int, time: Int, _ payload: Bytes, size: Int? = nil, compressed: Bool = false) {
        batches.append((type, time, payload, size ?? payload.count, compressed))
    }
    func set(_ change: @Sendable (isolated FakeStrap) -> Void) { change(self) }

    func write(_ bytes: [UInt8], to characteristic: StrapCharacteristic) async throws {
        guard characteristic == .control, !isSilent else { return }
        if bytes == [0x01] { await session?.receiveControl([0x02, 2, 1]); return }
        let (ack, raw) = reassembler.accept(bytes) { _ in true }
        guard let raw else {
            if let ack { await session?.receiveControl(ack.bytes) }
            return
        }
        if raw.isEncrypted, losesNextEncrypted {
            losesNextEncrypted = false
            await session?.receiveControl(StrapAck(messageID: raw.messageID, status: 3, chunkIndex: 0).bytes)
            return
        }
        if let ack { await session?.receiveControl(ack.bytes) }
        let payload = raw.isEncrypted
            ? try cipher!.decrypt(raw.body, messageID: raw.messageID, length: raw.length) : raw.body
        received.append((raw.endpoint, payload, raw.isEncrypted))
        await answer(raw.endpoint, payload)
    }

    func push(_ endpoint: Int, _ payload: Bytes) async {
        let id = nextID
        nextID = (id + 1) & 0xFF
        let encrypts = isSignedIn && endpoints.first { $0.0 == endpoint }?.1 == true
        let body = encrypts ? cipher!.encrypt(payload, messageID: id) : payload
        for chunk in makeChunks(
            endpoint: endpoint, messageID: id, body: body, plainLength: payload.count, encrypted: encrypts, mtu: 20, wantsAck: true
        ) { await session?.receiveData(chunk) }
    }

    private func answer(_ endpoint: Int, _ m: Bytes) async {
        switch (endpoint, m.first) {
        case (0x0000, 0x03):
            var w = ByteWriter()
            w.u8(4)
            w.u16(endpoints.count)
            for (id, encrypted) in endpoints { w.u16(id); w.u8(encrypted ? 1 : 0) }
            await push(endpoint, w.bytes)
        case (0x0082, 0x04):
            let shared = B163.sharedSecret(privateKey: pair.privateKey, peerPublicKey: Bytes(m[4...]))!
            // Counters are mirrored: what the phone sends with is what we receive with.
            cipher = ChannelCipher(sharedSecret: Bytes(shared[4..<8] + shared[0..<4] + shared[8...]), authKey: key)
            await push(endpoint, [0x10, 0x04, 1] + challenge + pair.publicKey)
        case (0x0082, 0x05):
            let expected = AES128.encrypt(challenge, key: key) + AES128.encrypt(challenge, key: cipher!.sessionKey)
            isSignedIn = Bytes(m[1...]) == expected
            await push(endpoint, [0x10, 0x05, isSignedIn ? 1 : 0x26])
        case (0x0015, 0x01): await push(endpoint, [2, 20, 0])
        case (0x0029, 0x03): await push(endpoint, [4, 1, 77, 1])
        case (0x0047, 0x05): await push(endpoint, [6, 1])
        case (0x0048, 0x03): await push(endpoint, [4, 1])
        case (0x0018, 0x03): await push(endpoint, [4, 1])
        case (0x004B, 0x01): await start(m)
        case (0x004B, 0x02): await transfer()
        case (0x004B, 0x03):
            acks.append(Int(m[1]))
            openType = nil
            await push(endpoint, [0x10, 0x03, 1])
        default: break
        }
    }

    private var current: (type: Int, time: Int, payload: Bytes, size: Int, compressed: Bool)?

    private func start(_ m: Bytes) async {
        guard openType == nil else { return await push(0x004B, [0x10, 0x01, 5]) }
        openType = Int(m[1])
        var r = ByteReader(m, at: 2)
        let since = try! StrapTime(&r).epoch
        current = batches.first { $0.type == openType && $0.time >= since }
        var w = ByteWriter()
        w.append([0x10, 0x01, 1])
        w.u32(current?.size ?? 0)
        w.append(StrapTime(epoch: current?.time ?? 0, timeZone: .current).bytes)
        w.u8(current?.compressed == true ? 1 : 0)
        await push(0x004B, w.bytes)
    }

    private func transfer() async {
        var wire = current!.payload
        var w = ByteWriter()
        w.append([0x10, 0x02, 1])
        w.u32(Int(CRC32.of(wire)))
        if damageNextTransfer { wire[0] ^= 1 }
        damageNextTransfer = false
        for (i, at) in stride(from: 0, to: wire.count, by: 19).enumerated() {
            if dropNextPacket, i == 1 { dropNextPacket = false; continue }
            await session?.receiveHistory([UInt8(i & 0xFF)] + wire[at..<min(at + 19, wire.count)])
        }
        await push(0x004B, w.bytes)
    }
}

final class SessionTests: XCTestCase {
    private let key = "00112233445566778899aabbccddeeff"
    private let t0 = 1_760_000_000

    private func connect(strapKey: String? = nil, timeout: TimeInterval = 20) async throws -> (StrapSession, FakeStrap) {
        let strap = FakeStrap(key: strapKey ?? key)
        let session = StrapSession(link: strap, timeout: timeout)
        await strap.attach(session)
        try await session.authenticate(with: AuthKey(key)!)
        return (session, strap)
    }

    func testSignInAndPlainRequests() async throws {
        let (session, _) = try await connect()
        let battery = try await session.battery()
        XCTAssertEqual(battery, Battery(level: 77, isCharging: true))
        try await session.setClock()
    }

    func testWrongKeyIsReported() async throws {
        do {
            _ = try await connect(strapKey: "ffffffffffffffffffffffffffffffff")
            XCTFail("signed in with the wrong key")
        } catch let error as AuthError {
            XCTAssertTrue(error.isKeyRejected)
        }
    }

    func testEncryptedRequestSurvivesALostMessage() async throws {
        let (session, strap) = try await connect()
        await strap.set { $0.losesNextEncrypted = true }
        try await session.vibrate([150, 150, 150])
        let last = await strap.received.last
        XCTAssertEqual(last?.endpoint, 0x18)
        XCTAssertEqual(last?.encrypted, true)
        XCTAssertEqual(last?.payload, Vibration.play([150, 150, 150]))
    }

    func testPushesBecomeEvents() async throws {
        let (session, strap) = try await connect()
        try await session.startHeartRate()
        await strap.push(0x0048, [5, 81, 0])
        await strap.push(0x0029, [5, 0, 60])
        var events = session.events.makeAsyncIterator()
        let first = await events.next(), second = await events.next()
        XCTAssertEqual(first, .heartRate(81))
        XCTAssertEqual(second, .battery(Battery(level: 60, isCharging: false)))
    }

    func testPingIsAnswered() async throws {
        let (_, strap) = try await connect()
        await strap.push(0x0015, [3])
        for _ in 0..<50 {
            if await strap.received.last?.payload == [4] { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("no pong")
    }

    private func minutes(_ count: Int) -> Bytes { Bytes((0..<count).map { _ in Bytes(hex: "7038085705000000")! }.joined()) }

    func testHistoryRunsToTheEnd() async throws {
        let (session, strap) = try await connect()
        // Over 256 packets, so the packet index wraps.
        await strap.add(1, time: t0, minutes(700), size: 700)
        await strap.add(1, time: t0 + 700 * 60, minutes(5), size: 5)
        var cursor = t0 - 86_400
        var total = 0
        while let (batch, next) = try await session.history(.activity, since: cursor) {
            total += batch.count
            guard let next, next > cursor else { break }
            cursor = next
        }
        XCTAssertEqual(total, 705)
        XCTAssertEqual(cursor, t0 + 705 * 60)
        let acks = await strap.acks
        XCTAssertEqual(acks, [1, 1, 1])
    }

    func testDamagedTransfersAreRetried() async throws {
        let (session, strap) = try await connect()
        await strap.add(1, time: t0, minutes(20), size: 20)
        await strap.set { $0.damageNextTransfer = true }
        let first = try await session.history(.activity, since: t0)
        XCTAssertEqual(first?.batch.count, 20)
        await strap.set { $0.dropNextPacket = true }
        let second = try await session.history(.activity, since: t0)
        XCTAssertEqual(second?.batch.count, 20)
        let acks = await strap.acks
        XCTAssertEqual(acks, [8, 1, 6, 1])
    }

    func testCompressedHistory() async throws {
        let (session, strap) = try await connect()
        // zlib of [40, 41, 42, 43, 44], stored.
        let packed = Bytes(hex: "7801010500faff" + "28292a2b2c")!
        var adler = (1, 0)
        for v in 40...44 { adler.0 += v; adler.1 += adler.0 }
        let sum: Bytes = [adler.1 >> 8, adler.1, adler.0 >> 8, adler.0].map { UInt8($0 & 0xFF) }
        await strap.add(19, time: t0, packed + sum, size: 5, compressed: true)
        let result = try await session.history(.stress, since: t0)
        XCTAssertEqual(result?.batch.count, 5)
    }

    func testDisconnectFailsWhatIsWaiting() async throws {
        let (session, strap) = try await connect()
        await strap.set { $0.isSilent = true }
        let waiting = Task { try await session.battery() }
        try await Task.sleep(nanoseconds: 100_000_000)
        await session.close()
        do {
            _ = try await waiting.value
            XCTFail("got a battery from nowhere")
        } catch { XCTAssertEqual(error as? StrapError, .disconnected) }
    }

    func testSilentStrapTimesOut() async throws {
        let (session, strap) = try await connect(timeout: 0.3)
        await strap.set { $0.isSilent = true }
        do {
            _ = try await session.history(.activity, since: t0)
            XCTFail("history from a silent strap")
        } catch { XCTAssertEqual(error as? StrapError, .timeout("004b")) }
    }
}
