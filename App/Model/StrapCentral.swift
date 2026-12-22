import CoreBluetooth
import HelioProtocol

/// Finds the strap, keeps it connected and moves bytes. It knows nothing about what they mean.
///
/// Everything runs on the main queue.
final class StrapCentral: NSObject {
    enum State: Equatable {
        case bluetoothOff, bluetoothDenied, idle, searching, connecting, connected
    }

    enum Packet {
        case control([UInt8]), data([UInt8]), history([UInt8])
    }

    private enum ID {
        static let huami = CBUUID(string: "FEE0")
        static let heartRateService = CBUUID(string: "180D")
        static let heartRate = CBUUID(string: "2A37")
        static let control = CBUUID(string: "00000016-0000-3512-2118-0009AF100700")
        static let data = CBUUID(string: "00000017-0000-3512-2118-0009AF100700")
        static let history = CBUUID(string: "00000005-0000-3512-2118-0009AF100700")
    }

    var onState: (State) -> Void = { _ in }
    /// The strap is ready for a new session. Packets arrive in order; the stream ends with the connection.
    var onLink: (PeripheralLink, AsyncStream<Packet>) -> Void = { _, _ in }
    /// From the standard heart-rate service, which needs no key.
    var onStandardHeartRate: (Int) -> Void = { _ in }
    var log: (String) -> Void = { _ in }

    /// Whether to open the strap's own channel, which needs the auth key.
    var opensChannel = false

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var link: PeripheralLink?
    private var packets: AsyncStream<Packet>.Continuation?
    private var waitingFor: Set<CBUUID> = []
    private var wantsConnection = false
    private let savedID = "strapIdentifier"

    private(set) var state = State.idle {
        didSet { if state != oldValue { onState(state) } }
    }

    func start() {
        wantsConnection = true
        if let central {
            if central.state == .poweredOn { connect() }
        } else {
            // Creating the manager is what makes iOS ask for Bluetooth permission.
            central = CBCentralManager(
                delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: "strap"]
            )
        }
    }

    func stop() {
        wantsConnection = false
        if central?.state == .poweredOn {
            central?.stopScan()
            if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        }
        closeLink()
        peripheral = nil
        state = .idle
    }

    /// Stops and forgets which strap was used.
    func forget() {
        stop()
        UserDefaults.standard.removeObject(forKey: savedID)
    }

    private func closeLink() {
        packets?.finish()
        packets = nil
        link?.fail()
        link = nil
        waitingFor = []
    }

    private func isStrap(_ name: String?) -> Bool {
        guard let name else { return false }
        return name.hasPrefix("Amazfit Helio Strap") || name.hasPrefix("Stuttgart")
    }

    private func connect() {
        guard wantsConnection, let central, central.state == .poweredOn, state != .connected else { return }
        if let peripheral { return connect(to: peripheral) }
        // A strap that's already on the phone (paired, or used by another app) doesn't advertise.
        let saved = UserDefaults.standard.string(forKey: savedID).flatMap(UUID.init)
        let present = central.retrieveConnectedPeripherals(withServices: [ID.huami, ID.heartRateService])
        if let found = present.first(where: { $0.identifier == saved }) ?? present.first(where: { isStrap($0.name) })
            ?? saved.flatMap({ central.retrievePeripherals(withIdentifiers: [$0]).first }) {
            return connect(to: found)
        }
        state = .searching
        log("looking for a strap")
        central.scanForPeripherals(withServices: nil)
    }

    private func connect(to found: CBPeripheral) {
        central?.stopScan()
        peripheral = found
        found.delegate = self
        state = .connecting
        // Has no timeout: iOS connects whenever the strap comes into range, in the background too.
        if found.state == .connected { found.discoverServices(nil) } else { central?.connect(found) }
    }
}

extension StrapCentral: CBCentralManagerDelegate {
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]
        peripheral = restored?.first
        peripheral?.delegate = self
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            state = .idle
            connect()
        case .unauthorized:
            closeLink()
            state = .bluetoothDenied
        default:
            closeLink()
            state = .bluetoothOff
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover found: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber
    ) {
        guard peripheral == nil, isStrap(advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? found.name) else { return }
        log("found \(found.name ?? "a strap")")
        connect(to: found)
    }

    func centralManager(_ central: CBCentralManager, didConnect found: CBPeripheral) {
        UserDefaults.standard.set(found.identifier.uuidString, forKey: savedID)
        found.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect found: CBPeripheral, error: Error?) {
        log("couldn't connect: \(error?.localizedDescription ?? "no reason given")")
        reconnect(found)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral found: CBPeripheral, error: Error?) {
        guard found == peripheral else { return }
        log("disconnected: \(error?.localizedDescription ?? "on request")")
        closeLink()
        reconnect(found)
    }

    private func reconnect(_ found: CBPeripheral) {
        guard wantsConnection else { return }
        state = .connecting
        // A moment's pause, so that a strap which keeps dropping us isn't hammered.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, wantsConnection, found == peripheral, state == .connecting else { return }
            connect(to: found)
        }
    }

    /// Ends this connection; a new one follows by itself.
    func dropConnection() {
        if let peripheral, central?.state == .poweredOn { central?.cancelPeripheralConnection(peripheral) }
    }
}

extension StrapCentral: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        if services.isEmpty { log("the strap listed no services") }
        for service in services where [ID.huami, ID.heartRateService].contains(service.uuid) {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let found = service.characteristics ?? []
        if service.uuid == ID.heartRateService {
            found.first { $0.uuid == ID.heartRate }.map { peripheral.setNotifyValue(true, for: $0) }
            if !opensChannel { state = .connected }
            return
        }
        guard opensChannel, link == nil else { return }
        guard let control = found.first(where: { $0.uuid == ID.control }), let data = found.first(where: { $0.uuid == ID.data }) else {
            return log("this device has no channel we know")
        }
        link = PeripheralLink(peripheral: peripheral, control: control, data: data)
        let listening = found.filter { [ID.control, ID.data, ID.history].contains($0.uuid) }
        // A connection iOS kept while the app was gone can still be listening.
        let silent = listening.filter { !$0.isNotifying }
        waitingFor = Set(silent.map(\.uuid))
        silent.forEach { peripheral.setNotifyValue(true, for: $0) }
        if silent.isEmpty { openLink() }
    }

    private func openLink() {
        guard let link else { return }
        let (stream, continuation) = AsyncStream.makeStream(of: Packet.self)
        packets = continuation
        state = .connected
        onLink(link, stream)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error { log("couldn't listen to \(characteristic.uuid): \(error.localizedDescription)") }
        if waitingFor.remove(characteristic.uuid) != nil, waitingFor.isEmpty { openLink() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value else { return }
        let bytes = [UInt8](value)
        switch characteristic.uuid {
        case ID.control: packets?.yield(.control(bytes))
        case ID.data: packets?.yield(.data(bytes))
        case ID.history: packets?.yield(.history(bytes))
        case ID.heartRate: if let bpm = HeartRate.parseMeasurement(bytes) { onStandardHeartRate(bpm) }
        default: break
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        link?.didWrite(error)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) { link?.flush() }
}

/// Writes in order and no faster than the radio takes them. Main queue only, which `@MainActor` enforces.
@MainActor
final class PeripheralLink: StrapLink {
    private struct Write {
        let bytes: Data
        let characteristic: CBCharacteristic
        let continuation: CheckedContinuation<Void, Error>
    }

    private let peripheral: CBPeripheral
    private let control: CBCharacteristic
    private let data: CBCharacteristic
    private var queue: [Write] = []
    private var awaitingResponse: Write?
    private var isClosed = false

    nonisolated init(peripheral: CBPeripheral, control: CBCharacteristic, data: CBCharacteristic) {
        self.peripheral = peripheral
        self.control = control
        self.data = data
    }

    private func type(for characteristic: CBCharacteristic) -> CBCharacteristicWriteType {
        characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
    }

    var maxWriteLength: Int {
        get async { peripheral.maximumWriteValueLength(for: .withoutResponse) }
    }

    func write(_ bytes: [UInt8], to characteristic: StrapCharacteristic) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            guard !isClosed else { return continuation.resume(throwing: StrapError.disconnected) }
            queue.append(Write(bytes: Data(bytes), characteristic: characteristic == .control ? control : data, continuation: continuation))
            send()
        }
    }

    private func send() {
        while awaitingResponse == nil, let next = queue.first {
            let type = type(for: next.characteristic)
            if type == .withoutResponse, !peripheral.canSendWriteWithoutResponse { return }
            queue.removeFirst()
            if type == .withResponse { awaitingResponse = next }
            peripheral.writeValue(next.bytes, for: next.characteristic, type: type)
            if type == .withoutResponse { next.continuation.resume() }
        }
    }

    private func finishWrite(_ error: Error?) {
        guard let write = awaitingResponse else { return }
        awaitingResponse = nil
        if let error { write.continuation.resume(throwing: error) } else { write.continuation.resume() }
        send()
    }

    private func close() {
        isClosed = true
        let waiting = [awaitingResponse].compactMap { $0 } + queue
        awaitingResponse = nil
        queue = []
        waiting.forEach { $0.continuation.resume(throwing: StrapError.disconnected) }
    }

    // CoreBluetooth calls these on the main queue.
    nonisolated func flush() { MainActor.assumeIsolated { send() } }
    nonisolated func didWrite(_ error: Error?) { MainActor.assumeIsolated { finishWrite(error) } }
    nonisolated func fail() { MainActor.assumeIsolated { close() } }
}
