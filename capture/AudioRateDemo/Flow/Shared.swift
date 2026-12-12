// Small pieces the screens share. No haptics anywhere: the phone records, and a buzz would land in the audio.
import SwiftUI

/// Hold-to-act, after the capture app's HoldButton (0.6 s press, a fill shows progress) but silent.
struct DemoHoldButton: View {
    let title: String
    var tint: Color = .red
    let action: () -> Void
    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            // Strong enough under white text in light and dark appearance; the press fills it darker.
            RoundedRectangle(cornerRadius: 14).fill(tint.opacity(0.8))
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.35)).frame(width: g.size.width * progress)
            }
            Text("Hold to \(title)").fontWeight(.semibold).foregroundStyle(.white)
        }
        .frame(height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.6, pressing: { pressing in
            withAnimation(pressing ? .linear(duration: 0.6) : .easeOut(duration: 0.15)) { progress = pressing ? 1 : 0 }
        }, perform: {
            progress = 0
            action()
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold to \(title)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

/// Input level, -80…0 dBFS.
struct LevelMeter: View {
    let dbfs: Double?

    var body: some View {
        let v = dbfs ?? -120
        let share = max(0, min(1, (v + 80) / 80))
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule().fill(v > -3 ? Color.red : Color.green).frame(width: g.size.width * share)
                }
            }
            .frame(height: 10)
            Text(dbfs == nil ? "Level: —" : String(format: "Level: %.0f dBFS", v))
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct StepPage<Content: View>: View {
    let title: String
    let id: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).font(.largeTitle.bold()).accessibilityIdentifier("demo.\(id).title")
                content
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct WideButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!enabled)
    }
}

/// A WideButton for an action that is not instant (Start workout, Check microphone, Start the count, Continue on the
/// age screen, Done on the summary). The press shows at once: the button disables (so a second tap cannot fire the
/// action twice) and the action runs about 30 ms later, after that state has had a frame to reach the screen. A small
/// spinner is added inside the button with a fade that starts after about 0.3 s. It is seen when the action awaits
/// (the microphone check, shown through `busy`). An action that holds the main thread until it returns (Start
/// workout, Done, Continue on the age screen, Start the count) may never show it: the fade is started and stepped by
/// SwiftUI on the main thread, which is busy, so for those only the pressed, disabled button is certain (not measured
/// in the simulator or on a phone). The button enables again when the action returns or fails. No sound, no haptic.
struct BusyWideButton: View {
    let title: String
    var enabled = true
    /// Shown as running from outside too (the microphone check runs while the flag is set).
    var busy = false
    let action: @MainActor () async -> Void
    @State private var running = false

    var body: some View {
        Button {
            guard !running, !busy else { return }
            running = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000)   // let the pressed, disabled state reach the screen
                await action()
                running = false
            }
        } label: {
            Text(title).fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 6)
                .overlay(alignment: .trailing) {
                    if running || busy {
                        ProgressView()
                            .tint(.white)
                            .transition(.opacity.animation(.easeIn(duration: 0.15).delay(0.3)))
                            .accessibilityLabel("Working")
                    }
                }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!enabled || running || busy)
    }
}

struct Warning: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A small uppercase label above a value (the live stat row, the summary tiles).
struct StatLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold)).tracking(0.8)
            .foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.7)   // one line, so the values in a row stay level
    }
}

/// One labelled number in the rounded face. `fixedDigits` is for clocks, which change every second and must not
/// shift; other values keep natural digit widths (a fixed-width 1 leaves a gap). VoiceOver reads `spoken`.
struct Stat: View {
    let label: String
    let value: String
    var unit: String?
    var fixedDigits = false
    let spoken: String

    private var font: Font { .system(.title3, design: .rounded).weight(.semibold) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            StatLabel(text: label)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(fixedDigits ? font.monospacedDigit() : font)
                if let unit { Text(unit).font(.footnote).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}

extension View {
    /// The summary's grouping surface.
    func card() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.secondary.opacity(0.12)))
    }
}
