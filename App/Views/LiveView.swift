import HelioAnalytics
import HelioProtocol
import SwiftUI

extension View {
    /// Streams heart rate and keeps the screen on while this is showing.
    func streamsHeartRate() -> some View { modifier(HeartRateStream()) }
}

private struct HeartRateStream: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .onAppear {
                model.strap.beginLive()
                UIApplication.shared.isIdleTimerDisabled = true
            }
            .onDisappear {
                model.strap.endLive()
                UIApplication.shared.isIdleTimerDisabled = false
            }
            .task { if model.mode == .sample { await model.strap.simulateLive() } }
    }
}

struct LiveView: View {
    @Environment(AppModel.self) private var model
    @State private var opened = Int(Date().timeIntervalSince1970)

    var body: some View {
        let zones = model.zones(at: Int(Date().timeIntervalSince1970))
        let recent = model.strap.live.suffix(600)
        ScrollView {
            VStack(spacing: 12) {
                Card {
                    // Ticks so that a reading that has gone stale disappears.
                    TimelineView(.periodic(from: .now, by: 2)) { _ in
                        VStack(spacing: 6) {
                            Text(model.strap.heartRate.map(String.init) ?? "–")
                                .font(.system(size: 96, weight: .semibold, design: .rounded))
                                .contentTransition(.numericText())
                            Text(caption(zones)).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                if recent.count > 5 {
                    Card("Last 10 minutes") { TimeChart(Array(recent), step: 5, color: Theme.red, unit: "bpm") }
                    Card("Time in zones") {
                        ZoneBars(effort: Effort(readings: model.strap.live, zones: zones), zones: zones)
                    }
                }
                Text("This is shown live and isn't recorded. The strap records your heart rate by itself, every minute.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            .padding()
        }
        .background(Theme.background)
        .navigationTitle("Live")
        .navigationBarTitleDisplayMode(.inline)
        .streamsHeartRate()
    }

    private func caption(_ zones: HeartRateZones) -> String {
        guard let bpm = model.strap.heartRate else {
            switch model.strap.status {
            case .ready: return "Waiting for a reading. Is the strap on?"
            case .heartRateOnly: return "Waiting. Heart Rate Push must be on in Zepp."
            default: return model.strap.status.text
            }
        }
        let zone = zones.zone(Double(bpm))
        return zone == 0 ? "bpm · below zone 1" : "bpm · zone \(zone)"
    }
}
