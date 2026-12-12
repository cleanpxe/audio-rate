// First-use coach marks on the live screen: three tips (the zone, the ~15 s lag, the "no reading" chip), one at a time,
// each dismissed with a tap. Seen once, never again: one UserDefaults flag (DEBUG `-demoResetTips 1` clears it at
// launch). The card sits above the Talking, Note and Stop controls and never covers them.
import SwiftUI

enum CoachTips {
    static let seenKey = "demo.tipsSeen"

    static let tips: [(symbol: String, text: String)] = [
        ("gauge.with.needle", "The large word is your zone, from Very light to Near maximal. The number is how much of your heart-rate reserve you are using."),
        ("clock.arrow.circlepath", "The reading lags about 15 seconds behind you. After you speed up or slow down, give it a moment."),
        ("waveform.slash", "\u{201C}No reading\u{201D} means the app could not hear your breathing, or you were talking. It comes back by itself."),
    ]

    /// DEBUG: `-demoResetTips 1` shows the tips again.
    static func resetIfAsked() {
        if DebugOptions.resetTips { UserDefaults.standard.removeObject(forKey: seenKey) }
    }
}

struct CoachMarkCard: View {
    @AppStorage(CoachTips.seenKey) private var seen = false
    @State private var index = 0

    var body: some View {
        if !seen, index < CoachTips.tips.count {
            let tip = CoachTips.tips[index]
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: tip.symbol).font(.title3).foregroundStyle(.tint)
                    Text(tip.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("demo.tips.text")
                }
                HStack {
                    Text("Tip \(index + 1) of \(CoachTips.tips.count)")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("demo.tips.count")
                    Spacer()
                    Button(index + 1 < CoachTips.tips.count ? "Next" : "Got it") {
                        if index + 1 < CoachTips.tips.count { index += 1 } else { seen = true }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("demo.tips.dismiss")
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor.opacity(0.5)))
            .shadow(radius: 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("demo.tips.card")
        }
    }
}
