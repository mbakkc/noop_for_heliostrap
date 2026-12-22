import Foundation

public enum StrapCharacteristic: Sendable {
    /// 0x0016: our chunks out, the strap's ACKs in.
    case control
    /// 0x0017: the strap's chunks in, our ACKs out.
    case data
}

/// The radio. The app implements it with CoreBluetooth, the tests with a simulated strap.
public protocol StrapLink: Sendable {
    /// The most bytes one write may carry right now.
    var maxWriteLength: Int { get async }
    func write(_ bytes: [UInt8], to characteristic: StrapCharacteristic) async throws
}

/// Things the strap says without being asked.
public enum StrapEvent: Equatable, Sendable {
    case heartRate(Int)
    case battery(Battery)
    case steps(StepTotals)
    case historyAvailable
    case findStopped
    case alarmsChanged
}

public enum StrapError: Error, Equatable, LocalizedError {
    case timeout(String)
    case unsupported(String)
    case disconnected
    case refused(String)
    case transfer(String)

    public var errorDescription: String? {
        switch self {
        case .timeout(let what): return "The strap didn't answer (\(what))."
        case .unsupported(let what): return "This strap's firmware doesn't support \(what)."
        case .disconnected: return "The strap disconnected."
        case .refused(let what): return "The strap refused: \(what)."
        case .transfer(let what): return "The transfer from the strap failed: \(what)."
        }
    }
}

/// One connection to the strap: handshake, encrypted requests, and history transfers.
///
/// Feed every notification to `receive…` in the order it arrived. All state is per connection, so make a new
/// session each time the strap connects.
public actor StrapSession {
    private struct Waiter {
        let endpoint: Int
        let matches: @Sendable (Bytes) -> Bool
        let continuation: CheckedContinuation<Bytes, Error>
    }

    /// The bulk half of a history transfer, which arrives outside the channel.
    private struct Transfer {
        var bytes: Bytes = []
        var lastPacket: Bytes = []
        var nextIndex = 0
        var hasGap = false
        var lastActivity = Date()
    }

    private static let maxTransfer = 8 << 20

    public nonisolated let events: AsyncStream<StrapEvent>
    private nonisolated let emit: AsyncStream<StrapEvent>.Continuation

    private let link: StrapLink
    private let log: @Sendable (String) -> Void
    private let timeout: TimeInterval

    private var reassembler = Reassembler()
    private var services = ServiceList()
    private var cipher: ChannelCipher?
    private var reportedMTU = 20
    private var nextMessageID = 0
    private var isClosed = false

    private var waiters: [Int: Waiter] = [:]
    /// The encrypted message whose ACK matters: its id, the status once it came, and who waits for it.
    private var pendingAck: (id: Int, status: Int?, waiter: CheckedContinuation<Void, Never>?)?
    private var versionWaiter: CheckedContinuation<Bytes, Error>?
    private var nextWaiterID = 0
    private var strapAcksEncrypted = true

    private var isSending = false
    private var sendQueue: [CheckedContinuation<Void, Never>] = []
    private var isFetching = false
    private var transfer: Transfer?

    /// - Parameter timeout: how long to wait for a history reply; the app keeps the default.
    public init(link: StrapLink, timeout: TimeInterval = 20, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.link = link
        self.timeout = timeout
        self.log = log
        (events, emit) = AsyncStream.makeStream(of: StrapEvent.self, bufferingPolicy: .bufferingNewest(256))
    }

    /// Fails everything in flight. Call it when the strap disconnects.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        cipher = nil
        let pending = waiters.values
        waiters = [:]
        pending.forEach { $0.continuation.resume(throwing: StrapError.disconnected) }
        pendingAck?.waiter?.resume()
        pendingAck = nil
        versionWaiter?.resume(throwing: StrapError.disconnected)
        versionWaiter = nil
        emit.finish()
    }

    // MARK: - Incoming

    /// A notification from 0x0016.
    public func receiveControl(_ packet: [UInt8]) {
        if let ack = StrapAck(packet: packet) {
            guard pendingAck?.id == ack.messageID else { return }
            pendingAck?.status = ack.status
            pendingAck?.waiter?.resume()
            pendingAck?.waiter = nil
        } else if packet.first == 0x02, let waiter = versionWaiter {
            versionWaiter = nil
            waiter.resume(returning: packet)
        }
    }

    /// A notification from 0x0017.
    public func receiveData(_ packet: [UInt8]) async {
        // The services and auth endpoints talk before the service list is known.
        let known = services
        let (ack, raw) = reassembler.accept(packet) {
            $0 == Endpoint.services || $0 == Endpoint.auth || known.has($0)
        }
        // Handle the message before suspending, so messages keep their order.
        if let raw { deliver(raw) }
        if let ack { try? await link.write(ack.bytes, to: .data) }
    }

    /// A notification from 0x0005: `index payload`, with the index wrapping at 256.
    public func receiveHistory(_ packet: [UInt8]) {
        guard var t = transfer, let index = packet.first else { return }
        t.lastActivity = Date()
        if Int(index) == t.nextIndex, t.bytes.count + packet.count <= Self.maxTransfer {
            t.bytes += packet.dropFirst()
            t.nextIndex = (t.nextIndex + 1) & 0xFF
            t.lastPacket = packet
        } else if packet != t.lastPacket {
            t.hasGap = true
        }
        transfer = t
    }

    private func deliver(_ raw: RawMessage) {
        var payload = raw.body
        if raw.isEncrypted {
            do {
                guard cipher != nil else { throw ChannelCipher.Failure.badChecksum }
                payload = try cipher!.decrypt(raw.body, messageID: raw.messageID, length: raw.length)
            } catch {
                log("dropped a message on \(hex(raw.endpoint)) that didn't decrypt: \(error)")
                return
            }
        }
        for (id, waiter) in waiters.sorted(by: { $0.key < $1.key })
        where waiter.endpoint == raw.endpoint && waiter.matches(payload) {
            waiters[id] = nil
            waiter.continuation.resume(returning: payload)
            return
        }
        handlePush(endpoint: raw.endpoint, payload)
    }

    private func handlePush(endpoint: Int, _ m: Bytes) {
        switch endpoint {
        case Endpoint.connection:
            // Keep-alive ping. Answering takes a send, which must not hold up incoming packets.
            if m.first == 0x03 { Task { try? await send([0x04], to: endpoint, wantsAck: false) } }
            if m.first == 0x02 { adoptMTU(m) }
        case Endpoint.services: services.apply(change: m)
        case Endpoint.heartRate: if let bpm = HeartRate.parsePush(m) { emit.yield(.heartRate(bpm)) }
        case Endpoint.battery: if let battery = Battery(message: m) { emit.yield(.battery(battery)) }
        case Endpoint.steps: if let steps = StepTotals(message: m) { emit.yield(.steps(steps)) }
        case Endpoint.history: if m.first == 0x11 { emit.yield(.historyAvailable) }
        case Endpoint.find: if m.first == 0x07 { emit.yield(.findStopped) }
        case Endpoint.alarms: if m.first == 0x0F { emit.yield(.alarmsChanged) }
        default: break
        }
    }

    private func adoptMTU(_ m: Bytes) {
        guard m.count >= 3 else { return }
        let value = Int(m[1]) | Int(m[2]) << 8
        if (20...244).contains(value) { reportedMTU = value }
    }

    // MARK: - Outgoing

    /// Messages go out whole and in order: their ids and the cipher's counter depend on it.
    private func lockSending() async {
        if isSending {
            await withCheckedContinuation { sendQueue.append($0) }
        } else {
            isSending = true
        }
    }

    private func unlockSending() {
        if sendQueue.isEmpty { isSending = false } else { sendQueue.removeFirst().resume() }
    }

    private func send(_ payload: Bytes, to endpoint: Int, wantsAck: Bool = true) async throws {
        await lockSending()
        defer { unlockSending() }
        if try await sendOnce(payload, to: endpoint, wantsAck: wantsAck) == AckStatus.packetLost {
            log("the strap lost a message on \(hex(endpoint)); sending it again")
            _ = try await sendOnce(payload, to: endpoint, wantsAck: wantsAck)
        }
    }

    /// Returns the strap's ACK status when one was waited for and came.
    private func sendOnce(_ payload: Bytes, to endpoint: Int, wantsAck: Bool) async throws -> Int? {
        guard !isClosed else { throw StrapError.disconnected }
        let mtu = max(20, min(reportedMTU, await link.maxWriteLength))
        let id = nextMessageID
        nextMessageID = (id + 1) & 0xFF
        let encrypts = services.isEncrypted(endpoint)
        var body = payload
        if encrypts {
            guard cipher != nil else { throw StrapError.unsupported("this before signing in") }
            body = cipher!.encrypt(payload, messageID: id)
        }
        let chunks = makeChunks(
            endpoint: endpoint, messageID: id, body: body, plainLength: payload.count,
            encrypted: encrypts, mtu: mtu, wantsAck: wantsAck || encrypts
        )
        guard encrypts, strapAcksEncrypted else {
            for chunk in chunks { try await link.write(chunk, to: .control) }
            return nil
        }
        // Note the id first: the ACK can arrive while the last write is still returning.
        pendingAck = (id, nil, nil)
        defer { pendingAck = nil }
        for chunk in chunks { try await link.write(chunk, to: .control) }
        await waitForAck(id)
        guard let status = pendingAck?.status else {
            if !isClosed {
                strapAcksEncrypted = false
                log("no ACK on \(hex(endpoint)); not waiting for them from now on")
            }
            return nil
        }
        return status
    }

    private func waitForAck(_ id: Int) async {
        guard let pending = pendingAck, pending.status == nil else { return }
        await withCheckedContinuation { continuation in
            pendingAck?.waiter = continuation
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                giveUpOnAck(id)
            }
        }
    }

    private func giveUpOnAck(_ id: Int) {
        guard pendingAck?.id == id else { return }
        pendingAck?.waiter?.resume()
        pendingAck?.waiter = nil
    }

    /// Sends `payload` and waits for the first message on the endpoint that `matches`.
    private func request(
        _ payload: Bytes, on endpoint: Int, timeout: TimeInterval = 10, wantsAck: Bool = true,
        matches: @escaping @Sendable (Bytes) -> Bool
    ) async throws -> Bytes {
        guard !isClosed else { throw StrapError.disconnected }
        let id = nextWaiterID
        nextWaiterID += 1
        return try await withCheckedThrowingContinuation { continuation in
            // Listen before sending, so a fast reply isn't missed.
            waiters[id] = Waiter(endpoint: endpoint, matches: matches, continuation: continuation)
            Task {
                do { try await send(payload, to: endpoint, wantsAck: wantsAck) } catch { fail(id, error) }
                await expire(id, endpoint: endpoint, after: timeout)
            }
        }
    }

    private func fail(_ id: Int, _ error: Error) {
        waiters.removeValue(forKey: id)?.continuation.resume(throwing: error)
    }

    private func expire(_ id: Int, endpoint: Int, after timeout: TimeInterval) async {
        var deadline = Date().addingTimeInterval(timeout)
        while waiters[id] != nil {
            // While history data is flowing, "no reply yet" only means the transfer is long.
            if endpoint == Endpoint.history, let t = transfer {
                deadline = max(deadline, t.lastActivity.addingTimeInterval(timeout))
                if t.hasGap { return fail(id, StrapError.transfer("a packet went missing")) }
            }
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return fail(id, StrapError.timeout(hex(endpoint))) }
            try? await Task.sleep(nanoseconds: UInt64(min(left, 0.5) * 1_000_000_000))
        }
    }

    private nonisolated func hex(_ endpoint: Int) -> String { String(format: "%04x", endpoint) }

    // MARK: - Connecting

    /// Finds out what the strap offers and signs in. Call it once both characteristics are notifying.
    public func authenticate(with key: AuthKey) async throws {
        let version = try await channelVersion()
        guard version.count >= 3, version[1] == 2, version[2] != 0 else {
            throw StrapError.unsupported("encrypted connections")
        }
        services = try ServiceList(reply: try await request([0x03], on: Endpoint.services, wantsAck: false) {
            $0.first == 0x04
        })
        guard services.has(Endpoint.auth) else { throw StrapError.unsupported("sign-in with a key") }

        let handshake = AuthHandshake(key: key)
        let exchange = try await authRequest(handshake.exchangeRequest)
        let (proof, cipher) = try handshake.prove(reply: exchange)
        try AuthHandshake.check(try await authRequest(proof))
        self.cipher = cipher
        log("signed in")

        if services.has(Endpoint.connection),
           let reply = try? await request([0x01], on: Endpoint.connection, matches: { $0.first == 0x02 }) {
            adoptMTU(reply)
        }
    }

    private func channelVersion() async throws -> Bytes {
        try await withCheckedThrowingContinuation { continuation in
            guard !isClosed else { return continuation.resume(throwing: StrapError.disconnected) }
            versionWaiter = continuation
            Task {
                do {
                    try await link.write([0x01], to: .control)
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    failVersion(StrapError.timeout("channel version"))
                } catch { failVersion(error) }
            }
        }
    }

    private func failVersion(_ error: Error) {
        versionWaiter?.resume(throwing: error)
        versionWaiter = nil
    }

    /// Auth replies are `10 command status …`; this returns them from the status on.
    private func authRequest(_ payload: Bytes) async throws -> Bytes {
        let command = payload[0]
        let reply = try await request(payload, on: Endpoint.auth, timeout: 15) {
            $0.count >= 3 && $0[0] == 0x10 && $0[1] == command
        }
        return Bytes(reply.dropFirst(2))
    }

    // MARK: - Everyday requests

    public func setClock(_ date: Date = Date(), timeZone: TimeZone = .current) async throws {
        let reply = try await request(StrapTime.setClock(date, timeZone: timeZone), on: Endpoint.time) { $0.first == 0x06 }
        guard reply.count >= 2, reply[1] == 1 else { throw StrapError.refused("setting the clock") }
    }

    public func battery() async throws -> Battery {
        let reply = try await request([0x03], on: Endpoint.battery) { $0.first == 0x04 }
        guard let battery = Battery(message: reply) else { throw StrapError.unsupported("this battery format") }
        return battery
    }

    /// Today's steps so far. The strap then sends updates as `.steps` events.
    public func stepsToday() async throws -> StepTotals {
        let reply = try await request([0x03], on: Endpoint.steps) { $0.first == 0x04 }
        guard let steps = StepTotals(message: reply) else { throw StrapError.unsupported("this step format") }
        _ = try? await request([0x05, 0x01], on: Endpoint.steps, matches: { $0.first == 0x06 })
        return steps
    }

    /// Starts live heart rate, delivered as `.heartRate` events. Call `keepHeartRateAlive` every 10 seconds.
    public func startHeartRate() async throws {
        try await send([0x04, 0x01], to: Endpoint.openApp)
        let reply = try await request([0x03, 0x01], on: Endpoint.heartRate) { $0.first == 0x04 }
        guard reply.count >= 2, reply[1] == 1 else { throw StrapError.refused("live heart rate") }
    }

    public func keepHeartRateAlive() async throws { try await send([0x04, 0x02], to: Endpoint.openApp) }

    public func stopHeartRate() async throws {
        try await send([0x04, 0x00], to: Endpoint.openApp)
        try await send([0x03, 0x00], to: Endpoint.heartRate)
    }

    /// Plays a vibration once: milliseconds on, off, on, …
    public func vibrate(_ pattern: [Int]) async throws {
        guard services.has(Endpoint.vibrate) else { throw StrapError.unsupported("vibration patterns") }
        _ = try await request(Vibration.play(pattern), on: Endpoint.vibrate) { $0.first == 0x04 }
    }

    /// Buzzes until `stopFinding`: the strap does not stop by itself.
    public func startFinding() async throws {
        guard services.has(Endpoint.find) else { throw StrapError.unsupported("Find strap") }
        _ = try await request([0x03], on: Endpoint.find) { $0.first == 0x04 }
    }

    public func stopFinding() async throws { try await send([0x06], to: Endpoint.find) }

    // MARK: - Alarms

    public func alarms() async throws -> (alarms: [StrapAlarm], support: AlarmSupport) {
        guard services.has(Endpoint.alarms) else { throw StrapError.unsupported("alarms") }
        let version = try await request(AlarmCodec.version, on: Endpoint.alarms) { $0.first == 0x02 }
        guard let support = AlarmCodec.support(version) else { throw StrapError.unsupported("this alarm format") }
        let list = try await request(AlarmCodec.list, on: Endpoint.alarms) { $0.first == 0x0A }
        return (try AlarmCodec.alarms(list, hasTitles: support.hasTitles), support)
    }

    public func save(_ alarm: StrapAlarm, isNew: Bool, support: AlarmSupport) async throws {
        try await alarmCommand(AlarmCodec.save(alarm, isNew: isNew, hasTitles: support.hasTitles))
    }

    public func deleteAlarm(_ index: Int) async throws { try await alarmCommand(AlarmCodec.delete(index)) }

    private func alarmCommand(_ payload: Bytes) async throws {
        let expected = payload[0] + 1
        let reply = try await request(payload, on: Endpoint.alarms) { $0.first == expected }
        guard reply.count >= 2, reply[1] == 1 else { throw StrapError.refused("changing the alarm") }
    }

    // MARK: - History

    /// Fetches one batch of `type` recorded since `since`, or nil when there's nothing newer.
    ///
    /// `next` is where to continue; it is nil, or not after `since`, once the type is done. Save the batch and
    /// `next` together. The strap keeps its copy, so a batch that wasn't saved can be fetched again.
    public func history(
        _ type: HistoryType, since: Int, timeZone: TimeZone = .current
    ) async throws -> (batch: HistoryBatch, next: Int?)? {
        guard services.has(Endpoint.history) else { throw StrapError.unsupported("history") }
        guard !isFetching else { throw StrapError.refused("a sync is already running") }
        isFetching = true
        defer { isFetching = false }

        guard let chunk = try await retrying({ try await self.fetch(type.rawValue, since, timeZone) }) else { return nil }
        var (batch, next): (HistoryBatch, Int?)
        do {
            (batch, next) = try HistoryParser.parse(type, chunk, timeZone: timeZone)
        } catch where type == .workout {
            // One workout we can't read must not hide the ones after it.
            log("skipped a workout: \(error.localizedDescription)")
            return (.readings([]), chunk.headerTime + 1)
        }
        if case .workout(var workout) = batch {
            // The strap hands out a workout's heart rate for the same start time, right after its summary.
            if let detail = try await retrying({ try await self.fetch(HistoryType.workoutDetail, since, timeZone) }) {
                do { workout.heartRate = try HistoryParser.workoutHeartRate(detail.payload) } catch {
                    log("workout detail unreadable: \(error)")
                }
            }
            batch = .workout(workout)
        }
        return (batch, next)
    }

    private func retrying(_ fetch: () async throws -> HistoryChunk?) async throws -> HistoryChunk? {
        for attempt in 1...2 {
            do { return try await fetch() } catch let error as StrapError {
                guard case .transfer(let reason) = error, !isClosed else { throw error }
                log("history attempt \(attempt) failed: \(reason)")
            }
        }
        return try await fetch()
    }

    /// START, TRANSFER, then an ACK in every case: the strap refuses the next START until it gets one.
    private func fetch(_ code: Int, _ since: Int, _ timeZone: TimeZone) async throws -> HistoryChunk? {
        var status = 4
        do {
            let chunk = try await exchange(code, since, timeZone, status: &status)
            try await acknowledge(1)
            return chunk
        } catch {
            transfer = nil
            if !isClosed { try? await acknowledge(status) }
            throw error
        }
    }

    private func acknowledge(_ status: Int) async throws {
        _ = try await historyCommand([0x03, UInt8(status)])
    }

    private func historyCommand(_ payload: Bytes) async throws -> Bytes {
        let command = payload[0]
        return try await request(payload, on: Endpoint.history, timeout: timeout) {
            $0.count >= 3 && $0[0] == 0x10 && $0[1] == command
        }
    }

    private func exchange(
        _ code: Int, _ since: Int, _ timeZone: TimeZone, status: inout Int
    ) async throws -> HistoryChunk? {
        let request = [0x01, UInt8(code)] + StrapTime(epoch: since, timeZone: timeZone).bytes + [0x01]
        var start = ByteReader(try await historyCommand(request), at: 2)
        let startStatus = try start.u8()
        guard startStatus == 1 else {
            status = startStatus
            // Invalid state or busy: an earlier transfer was left open. Our ACK closes it, so try again.
            if startStatus == 5 || startStatus == 7 { throw StrapError.transfer("the strap was busy") }
            throw StrapError.refused("history type \(code), status \(startStatus)")
        }
        let size = try start.u32()
        guard size > 0 else { return nil }
        let headerTime = try StrapTime(&start).epoch
        let isCompressed = start.remaining > 0 ? try start.u8() == 1 : false

        transfer = Transfer()
        let end = try await historyCommand([0x02])
        // The last data packets can trail the end notice, which comes over another characteristic.
        guard end.count >= 7, end[2] == 1 else { throw StrapError.transfer("it ended early") }
        var trailer = ByteReader(end, at: 3)
        let expected = try trailer.u32()
        for _ in 0..<5 where Int(CRC32.of(transfer?.bytes ?? [])) != expected {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let wire = transfer?.bytes ?? []
        let hasGap = transfer?.hasGap ?? true
        transfer = nil
        guard Int(CRC32.of(wire)) == expected else {
            status = hasGap ? 6 : 8
            throw StrapError.transfer(hasGap ? "a packet went missing" : "the checksum was wrong")
        }
        var payload = wire
        if isCompressed {
            do { payload = try Inflate.zlib(wire) } catch {
                status = 13
                throw StrapError.transfer("it didn't decompress")
            }
        }
        guard payload.count >= size else {
            status = 14
            throw StrapError.transfer("it was \(payload.count) of \(size) bytes")
        }
        return HistoryChunk(payload: payload, headerTime: headerTime, size: size)
    }
}
