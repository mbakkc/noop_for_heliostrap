import SwiftUI

struct MoreView: View {
    enum Screen: String, CaseIterable, Identifiable {
        case live, breathe, intervals, alarms, strap, settings

        var id: Self { self }

        var label: (String, String) {
            switch self {
            case .live: ("Live heart rate", "heart.fill")
            case .breathe: ("Breathe", "wind")
            case .intervals: ("Intervals", "timer")
            case .alarms: ("Alarms", "alarm.fill")
            case .strap: ("Strap", "sensor.tag.radiowaves.forward.fill")
            case .settings: ("Settings", "gearshape.fill")
            }
        }
    }

    // `-screen live` as a launch argument opens the app there.
    @State private var path = UserDefaults.standard.string(forKey: "screen").flatMap(Screen.init).map { [$0] } ?? []

    var body: some View {
        NavigationStack(path: $path) {
            List(Screen.allCases) { screen in
                NavigationLink(value: screen) { Label(screen.label.0, systemImage: screen.label.1) }
            }
            .navigationTitle("More")
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .live: LiveView()
                case .breathe: BreatheView()
                case .intervals: IntervalsView()
                case .alarms: AlarmsView()
                case .strap: StrapView()
                case .settings: SettingsView()
                }
            }
        }
    }
}
