import Foundation
import HelioAnalytics
import HelioProtocol
import HelioStore
import Observation

@MainActor @Observable
final class AppModel {
    enum Mode: String { case new, strap, sample }

    private(set) var mode: Mode
    private(set) var days: [DaySummary] = []
    private(set) var workouts: [WorkoutRecord] = []
    private(set) var isLoading = true
    private(set) var problem: String?
    private(set) var strap: Strap
    /// The day on screen; nil follows today.
    var selectedDay: Date?
    var hasProblem: Bool {
        get { problem != nil }
        set { if !newValue { problem = nil } }
    }
    var profile: Profile {
        didSet {
            guard profile != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(profile), forKey: "profile")
            Task { await reload() }
        }
    }

    var day: DaySummary? { days.first { $0.day == selectedDay } ?? days.last }

    /// The workouts that started on the day on screen.
    var dayWorkouts: [WorkoutRecord] {
        guard let day else { return [] }
        return workouts.filter { Calendar.current.isDate(.init(epoch: $0.start), inSameDayAs: day.day) }
    }

    func zones(at time: Int) -> HeartRateZones {
        (days.last { $0.day <= Date(epoch: time) } ?? days.last)?.zones
            ?? HeartRateZones(resting: 60, maximum: profile.maxHeartRate(inYear: Calendar.current.component(.year, from: .now)))
    }

    @ObservationIgnored private var store: Store
    @ObservationIgnored private var reloads = 0

    init() {
        let defaults = UserDefaults.standard
        mode = defaults.string(forKey: "mode").flatMap(Mode.init) ?? .new
        profile = defaults.data(forKey: "profile").flatMap { try? JSONDecoder().decode(Profile.self, from: $0) } ?? Profile()
        var opening: String?
        do { store = try Self.openStore() } catch {
            opening = "Your data couldn't be opened, so nothing new is being saved. \(error.localizedDescription)"
            store = try! Store(path: ":memory:")
        }
        strap = Strap(store: store)
        problem = opening
        if mode == .sample { useSampleStore() }
        strap.onNewData = { [weak self] in await self?.reload() }
        // Here rather than when a screen appears: iOS can relaunch the app in the background for the strap.
        if mode == .strap { strap.start() }
    }

    private static func openStore() throws -> Store {
        let folder = URL.applicationSupportDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Readable after the first unlock, so a background sync works with the phone locked.
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: folder.path
        )
        return try Store(path: folder.appending(path: "helio.sqlite").path)
    }

    private func useSampleStore() {
        store = try! Store(path: ":memory:")
        strap = Strap(store: store)
    }

    func launch() async {
        if mode == .sample { await fillSample() }
        await reload()
    }

    private func fillSample() async {
        do { try await SampleData.fill(store) } catch { problem = error.localizedDescription }
    }

    func reload() async {
        reloads += 1
        let turn = reloads
        do {
            let inputs = try await store.days()
            let profile = profile
            let summaries = await Task.detached { Summarizer.summarize(inputs, profile: profile) }.value
            let workouts = try await store.workouts()
            // A later reload may have overtaken this one.
            guard turn == reloads else { return }
            (days, self.workouts) = (summaries, workouts)
        } catch { problem = error.localizedDescription }
        isLoading = false
    }

    func becameActive() {
        guard mode == .strap else { return }
        strap.syncIfStale(after: 10 * 60)
        // The day may have changed since the app was last open.
        Task { await reload() }
    }

    // MARK: - Setup

    private func set(_ mode: Mode) {
        self.mode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "mode")
    }

    /// - Parameter key: nil for heart rate only.
    func useStrap(key: AuthKey?) {
        if let key, !Keychain.save(key) {
            problem = "The key couldn't be saved in the Keychain."
            return
        }
        if key == nil { Keychain.delete() }
        set(.strap)
        strap.restart()
        Task { await reload() }
    }

    func showSample() async {
        useSampleStore()
        set(.sample)
        await fillSample()
        await reload()
    }

    /// Back to the welcome screen. Recorded data stays.
    func leaveSample() {
        do {
            store = try Self.openStore()
            strap = Strap(store: store)
            strap.onNewData = { [weak self] in await self?.reload() }
            set(.new)
            Task { await reload() }
        } catch { problem = error.localizedDescription }
    }

    func forgetStrap() {
        strap.forget()
        set(.new)
    }

    // MARK: - Data

    func readings(_ type: HistoryType, on day: DaySummary) async -> [Reading] {
        let from = Int(day.day.timeIntervalSince1970)
        return (try? await store.readings(type, from: from, to: from + 86_400)) ?? []
    }

    func minutes(from: Int, to: Int) async -> [ActivityMinute] {
        (try? await store.minutes(from: from, to: to)) ?? []
    }

    func export() async throws -> [URL] {
        try await store.exportCSV(to: URL.temporaryDirectory.appending(path: "HelioNoop export"))
    }

    func eraseData() async {
        do {
            try await store.eraseEverything()
            strap.dataWasErased()
        } catch { problem = error.localizedDescription }
        await reload()
    }
}
