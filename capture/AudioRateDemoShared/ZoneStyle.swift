// Zone colours, bounds and short names: one table, compiled into the app (live trace, summary charts) and into the
// widget extension (Live Activity).
import SwiftUI
import AudioRateCore

/// Zone colours and bounds shared by the live trace, the summary and the Live Activity.
enum ZoneStyle {
    static func color(_ z: Zone) -> Color {
        switch z {
        case .veryLight: return .gray
        case .light: return .blue
        case .moderate: return .green
        case .vigorous: return .orange
        case .nearMaximal: return .red
        }
    }

    /// The zone's band on the 0–100 scale (cuts 30/40/60/90).
    static func bounds(_ z: Zone) -> ClosedRange<Double> {
        switch z {
        case .veryLight: return 0...30
        case .light: return 30...40
        case .moderate: return 40...60
        case .vigorous: return 60...90
        case .nearMaximal: return 90...100
        }
    }

    /// The zone's own name; "Near max" only where space is short (the live trace's gutter).
    static func shortName(_ z: Zone) -> String { z.shortName }
}
