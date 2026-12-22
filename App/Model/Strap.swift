import Foundation
import HelioProtocol
import HelioStore
import Observation
import UIKit

/// The strap as the app sees it: whether it's there, what it says now, and what it can be told.
@MainActor @Observable
final class Strap {
    enum Status: Equatable {
        case off
        case bluetoothOff, bluetoothDenied
        case searching, connecting, signingIn
        /// Connected through the standard heart-rate service only.
        case heartRateOnly
        case ready
        case failed(String)

        var text: String {
            switch self {
            case .off: "Not set up"
            case .bluetoothOff: "Bluetooth is off"
            case .bluetoothDenied: "No Bluetooth permission"
            case .searching: "Looking for your strap"
            case .connecting: "Waiting for your strap"
            case .signingIn: "Signing in"
            case .heartRateOnly: "Heart rate only"
            case .ready: "Connected"
            case .failed: "Couldn't sign in"
            }
        }
    }

    private(set) var status = Status.off
    private(set) var battery: Battery?
    private(set) var steps: StepTotals?
    private(set) var isSyncing = false
    private(set) var syncProgress = 0.0
    private(set) var lastSync = UserDefaults.standard.object(forKey: "lastSync") as? Date
    private(set) var syncProblem: String?
    private(set) var isFinding = false
    /// Recent live heart rate, oldest first.
    private(set) var live: [Reading] = []
    private(set) var logLines: [String] = []

    var heartRate: Int? {
        guard let last = live.last, Date().timeIntervalSince1970 - Double(last.time) < 15 else { return nil }
        return Int(last.value)
    }

    var isReady: Bool { status == .ready }

    @ObservationIgnored var onNewData: () async -> Void = {}
    @ObservationIgnored private let store: Store
    @ObservationIgnored private let central = StrapCentral()
    @ObservationIgnored private var session: StrapSession?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var liveViewers = 0
    @ObservationIgnored private var lastAttempt = Date.distantPast
    /// Why the strap turned the key down. Kept until the key is changed.
    @ObservationIgnored private var rejection: String?
    @ObservationIgnored private var keepAlive: Task<Void, Never>?

    init(store: Store) {
        self.store = store
        central.onState = { [weak self] state in MainActor.assumeIsolated { self?.changed(to: state) } }
        central.onLink = { [weak self] link, packets in MainActor.assumeIsolated { self?.begin(link, packets) } }
        central.onStandardHeartRate = { [weak self] bpm in MainActor.assumeIsolated { self?.received(bpm) } }
        central.log = { [weak self] line in MainActor.assumeIsolated { self?.log(line) } }
    }

    // MARK: - Connection

    /// Connects now and keeps reconnecting. Without a saved key only heart rate is available.
    func start() {
        central.opensChannel = Keychain.load() != nil
        central.start()
    }

    /// Picks up a key that was just added, changed or removed.
    func restart() {
        rejection = nil
        central.stop()
        endSession()
        start()
    }

    func forget() {
        rejection = nil
        central.forget()
        endSession()
        Keychain.delete()
        (status, battery, steps, live) = (.off, nil, nil, [])
    }

    private func changed(to state: StrapCentral.State) {
        if state != .connected { endSession() }
        switch state {
        case .idle: status = rejection.map(Status.failed) ?? .off
        case .bluetoothOff: status = .bluetoothOff
        case .bluetoothDenied: status = .bluetoothDenied
        case .searching: status = .searching
        case .connecting: status = .connecting
        case .connected: status = central.opensChannel ? .signingIn : .heartRateOnly
        }
    }

    private func endSession() {
        tasks.forEach { $0.cancel() }
        tasks = []
        keepAlive?.cancel()
        keepAlive = nil
        isFinding = false
        isSyncing = false
        if let session { Task { await session.close() } }
        session = nil
    }

    private func begin(_ link: PeripheralLink, _ packets: AsyncStream<StrapCentral.Packet>) {
        guard let key = Keychain.load() else { return }
        endSession()
        let session = StrapSession(link: link) { [weak self] line in Task { @MainActor in self?.log(line) } }
        self.session = session
        status = .signingIn
        tasks = [
            // Its own task, and the only reader, so the session sees packets in the order they arrived.
            Task.detached {
                for await packet in packets {
                    switch packet {
                    case .control(let bytes): await session.receiveControl(bytes)
                    case .data(let bytes): await session.receiveData(bytes)
                    case .history(let bytes): await session.receiveHistory(bytes)
                    }
                }
                await session.close()
            },
            Task { for await event in session.events { handle(event) } },
            Task { await signIn(session, key) },
        ]
    }

    private func signIn(_ session: StrapSession, _ key: AuthKey) async {
        do {
            try await session.authenticate(with: key)
        } catch {
            guard self.session === session else { return }
            log("sign-in failed: \(error.localizedDescription)")
            if let error = error as? AuthError, error.isKeyRejected {
                // Trying again can't help, and would keep the strap from other apps.
                rejection = error.localizedDescription
                central.stop()
            } else {
                try? await Task.sleep(for: .seconds(20))
                if self.session === session { central.dropConnection() }
            }
            return
        }
        guard self.session === session else { return }
        status = .ready
        do { try await session.setClock() } catch { log("couldn't set the clock: \(error.localizedDescription)") }
        battery = (try? await session.battery()) ?? battery
        steps = (try? await session.stepsToday()) ?? steps
        if liveViewers > 0 { startLive() }
        await sync()
    }

    private func handle(_ event: StrapEvent) {
        switch event {
        case .heartRate(let bpm): received(bpm)
        case .battery(let value): battery = value
        case .steps(let value): steps = value
        case .findStopped: isFinding = false
        case .historyAvailable, .alarmsChanged: break
        }
        // The strap's own messages also wake the app in the background, so they double as the sync timer.
        syncIfStale()
    }

    // MARK: - Sync

    func syncIfStale(after interval: TimeInterval = 30 * 60) {
        // A failing sync waits too: heart rate alone would otherwise ask for one every second.
        guard isReady, !isSyncing, Date().timeIntervalSince(lastSync ?? .distantPast) > interval,
              Date().timeIntervalSince(lastAttempt) > 5 * 60 else { return }
        Task { await sync() }
    }

    func sync() async {
        guard let session, isReady, !isSyncing else { return }
        isSyncing = true
        lastAttempt = Date()
        syncProgress = 0
        // Asks iOS for time to finish when the app has just been left.
        let background = BackgroundTime()
        defer { background.end() }
        do {
            let result = try await HistorySync.run(session: session, store: store) { [weak self] progress in
                await self?.show(progress)
            }
            log("synced \(result.records) records")
            result.failures.forEach { log("not synced: \($0)") }
            syncProblem = result.failures.isEmpty ? nil : "Some data didn't sync. It will be tried again."
            if result.failures.count < HistoryType.allCases.count {
                lastSync = Date()
                UserDefaults.standard.set(lastSync, forKey: "lastSync")
            }
        } catch {
            log("sync stopped: \(error.localizedDescription)")
            syncProblem = error is CancellationError ? nil : "Sync stopped: \(error.localizedDescription)"
        }
        // A reconnect during the sync has a session, and maybe a sync, of its own.
        if self.session === session || self.session == nil { isSyncing = false }
        await onNewData()
    }

    private func show(_ progress: Double) { syncProgress = progress }

    func dataWasErased() {
        lastSync = nil
        UserDefaults.standard.removeObject(forKey: "lastSync")
    }

    // MARK: - Live heart rate

    /// Every screen that shows live heart rate calls this, and `endLive` when it closes.
    func beginLive() {
        liveViewers += 1
        if liveViewers == 1 { startLive() }
    }

    func endLive() {
        liveViewers = max(0, liveViewers - 1)
        guard liveViewers == 0 else { return }
        keepAlive?.cancel()
        keepAlive = nil
        if let session, isReady { Task { try? await session.stopHeartRate() } }
    }

    private func startLive() {
        guard let session, isReady, keepAlive == nil else { return }
        keepAlive = Task {
            do {
                try await session.startHeartRate()
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(10))
                    try await session.keepHeartRateAlive()
                }
            } catch {
                if !(error is CancellationError) { log("live heart rate stopped: \(error.localizedDescription)") }
            }
        }
    }

    private func received(_ bpm: Int) {
        guard HeartRate.validRange.contains(bpm) else { return }
        let now = Int(Date().timeIntervalSince1970)
        if live.last?.time == now { live.removeLast() }
        live.append(Reading(time: now, value: Double(bpm)))
        if live.count > 3600 { live.removeFirst(live.count - 3600) }
    }

    /// Fills the live screen in the sample.
    func simulateLive() async {
        var second = 0.0
        let now = Int(Date().timeIntervalSince1970)
        live = (0..<240).map { Reading(time: now - 240 + $0, value: (118 + 16 * sin(Double($0) / 30) + 3 * sin(Double($0) / 4)).rounded()) }
        while !Task.isCancelled {
            received(Int(118 + 14 * sin(second / 25) + 3 * sin(second / 3)))
            second += 1
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: - Commands

    /// Milliseconds on, off, on… Does nothing without a signed-in strap.
    func buzz(_ pattern: [Int]) {
        guard let session, isReady else { return }
        Task { try? await session.vibrate(pattern) }
    }

    func toggleFind() async throws {
        guard let session, isReady else { throw StrapError.disconnected }
        if isFinding { try await session.stopFinding() } else { try await session.startFinding() }
        isFinding.toggle()
    }

    func alarms() async throws -> (alarms: [StrapAlarm], support: AlarmSupport) {
        guard let session, isReady else { throw StrapError.disconnected }
        return try await session.alarms()
    }

    func save(_ alarm: StrapAlarm, isNew: Bool, support: AlarmSupport) async throws {
        guard let session, isReady else { throw StrapError.disconnected }
        try await session.save(alarm, isNew: isNew, support: support)
    }

    func deleteAlarm(_ index: Int) async throws {
        guard let session, isReady else { throw StrapError.disconnected }
        try await session.deleteAlarm(index)
    }

    // MARK: - Log

    func log(_ line: String) {
        logLines.append("\(Date().formatted(.dateTime.hour().minute().second())) \(line)")
        if logLines.count > 500 { logLines.removeFirst(100) }
    }
}

/// Time to finish something after the app is left. Must be given back when iOS says so, or it ends the app.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.end() } }
    }

    func end() {
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
