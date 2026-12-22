import HelioAnalytics
import HelioProtocol
import SwiftUI

/// Colours checked together for contrast and colour-blind separation on `card`.
enum Theme {
    static let background = Color("Background")
    static let card = Color(hex: 0x191919)
    static let track = Color(hex: 0x383838)
    static let secondary = Color(hex: 0x9C9C9C)

    static let blue = Color(hex: 0x338CED)
    static let violet = Color(hex: 0x9887EF)
    static let red = Color(hex: 0xEB6263)

    /// Zones 1 to 5: one hue, brighter as it gets harder.
    static let zones = [0x1757AC, 0x2370CD, 0x338CED, 0x6AABF1, 0x9DC8F7].map { Color(hex: $0) }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    init(hex: Int) { self.init(hex: UInt32(hex)) }
}

extension Charge.Band {
    var color: Color {
        switch self {
        case .high: Color(hex: 0x0AAC23)
        case .medium: Color(hex: 0xFBB315)
        case .low: Color(hex: 0xDC3C3D)
        }
    }

    var label: String {
        switch self {
        case .high: "High"
        case .medium: "Medium"
        case .low: "Low"
        }
    }

    var symbol: String {
        switch self {
        case .high: "arrow.up.circle.fill"
        case .medium: "equal.circle.fill"
        case .low: "arrow.down.circle.fill"
        }
    }
}

extension StageKind {
    var color: Color {
        switch self {
        case .awake: Color(hex: 0xD28E05)
        case .rem: Color(hex: 0x9887EF)
        case .light: Color(hex: 0x00A888)
        case .deep: Color(hex: 0x2370CD)
        }
    }

    var label: String {
        switch self {
        case .awake: "Awake"
        case .rem: "REM"
        case .light: "Light"
        case .deep: "Deep"
        }
    }

    /// Top to bottom on a hypnogram.
    static let ordered: [StageKind] = [.awake, .rem, .light, .deep]
}

extension TrainingLoad.State {
    var label: String {
        switch self {
        case .building: "Building"
        case .low: "Low"
        case .steady: "Steady"
        case .high: "High"
        }
    }

    var explanation: String {
        switch self {
        case .building: "This needs two weeks of data to compare against."
        case .low: "You did clearly less this week than in the last four weeks."
        case .steady: "This week is in line with your last four weeks."
        case .high: "You did clearly more this week than in the last four weeks."
        }
    }
}

extension WorkoutRecord {
    /// Zepp's sport numbers, as far as they're known.
    private static let sports: [Int: (String, String)] = [
        1: ("Outdoor run", "figure.run"), 2: ("Treadmill", "figure.run"), 3: ("Walk", "figure.walk"),
        4: ("Outdoor cycling", "figure.outdoor.cycle"), 6: ("Pool swim", "figure.pool.swim"),
        7: ("Open-water swim", "figure.open.water.swim"), 8: ("Indoor cycling", "figure.indoor.cycle"),
        11: ("Trail run", "figure.run"), 15: ("Hike", "figure.hiking"), 23: ("Rowing machine", "figure.rower"),
        24: ("Indoor fitness", "figure.mixed.cardio"), 40: ("Indoor walk", "figure.walk"),
        50: ("Core training", "figure.core.training"), 52: ("Strength training", "figure.strengthtraining.traditional"),
        143: ("Spinning", "figure.indoor.cycle"), 215: ("Dog walk", "figure.walk"), 222: ("Hyrox", "figure.cross.training"),
        224: ("Mountain hike", "figure.hiking"), 225: ("Rucking", "figure.hiking"), 226: ("Hybrid training", "figure.cross.training"),
    ]

    var name: String { Self.sports[sportCode]?.0 ?? "Workout" }
    var symbol: String { Self.sports[sportCode]?.1 ?? "figure.mixed.cardio" }
}

extension Date {
    init(epoch: Int) { self.init(timeIntervalSince1970: TimeInterval(epoch)) }

    var time: String { formatted(date: .omitted, time: .shortened) }

    var dayName: String {
        if Calendar.current.isDateInToday(self) { return "Today" }
        if Calendar.current.isDateInYesterday(self) { return "Yesterday" }
        return formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

/// "7 h 05 min"
func duration(_ minutes: Double) -> String {
    let total = Int(minutes.rounded())
    return total < 60 ? "\(total) min" : "\(total / 60) h \(String(format: "%02d", total % 60)) min"
}

/// "42:10"
func clock(_ seconds: Int) -> String {
    let seconds = max(0, seconds)
    return seconds < 3600
        ? String(format: "%d:%02d", seconds / 60, seconds % 60)
        : String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
}

extension Double {
    var whole: String { Int(rounded()).formatted() }
    var tenth: String { formatted(.number.precision(.fractionLength(1))) }
}
