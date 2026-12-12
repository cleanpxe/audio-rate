// The session's Live Activity: the lock-screen banner and the Dynamic Island (compact, minimal, expanded). It only
// draws what the app sent: every word and number comes from AudioRateCore's IslandMapping.face (IslandFace), which
// shows no number, zone or clock once the system calls the content stale (20 s after the last update). The number
// appears once in each presentation. The ceiling marker is the live screen's sentence and symbol, whole or not at
// all (the compact and minimal views leave it out). The countdown and the elapsed time are system timer texts, so
// they tick without updates. No buttons: a tap opens the app. No audio, no model, no networking here.
import ActivityKit
import SwiftUI
import WidgetKit
import AudioRateCore

struct DemoActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DemoActivityAttributes.self) { context in
            LockScreenView(face: IslandMapping.face(context.state, stale: context.isStale))
        } dynamicIsland: { context in
            let face = IslandMapping.face(context.state, stale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        ZoneDot(zone: face.zone)
                        Text(face.short).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if let value = face.value {
                            Text(value).font(.title2.bold()).monospacedDigit()
                        } else if case .countdown(let ends) = face.clock {
                            Countdown(ends: ends).font(.title2.bold()).frame(maxWidth: 72, alignment: .trailing)
                        }
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedDetail(face: face)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    ZoneDot(zone: face.zone)
                    Text(face.compact).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
            } compactTrailing: {
                if let value = face.value {
                    Text(value).font(.caption.weight(.semibold)).monospacedDigit()
                } else if case .countdown(let ends) = face.clock {
                    // A timer text takes all the width it is offered; the compact view has little.
                    Countdown(ends: ends).font(.caption.weight(.semibold)).frame(width: 40)
                } else {
                    Image(systemName: "waveform").font(.caption).accessibilityHidden(true)
                }
            } minimal: {
                if let number = face.number {
                    Text(number).font(.caption.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.7)
                } else if case .countdown(let ends) = face.clock {
                    Countdown(ends: ends).font(.caption2).minimumScaleFactor(0.6).frame(width: 34)
                } else {
                    ZoneDot(zone: nil)
                }
            }
            .keylineTint(face.zone.map(ZoneStyle.color))
        }
    }
}

/// The lock-screen banner. Rest: the instruction and the countdown. Workout: zone name, percent with what it is
/// under it, the five-segment zone bar with the current zone lit, the ceiling marker, elapsed time. System colours only, so it reads in both colour schemes.
private struct LockScreenView: View {
    let face: IslandFace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ZoneDot(zone: face.zone)
                Text(face.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8).layoutPriority(1)
                Spacer(minLength: 8)
                if let value = face.value {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(value).font(.title2.bold()).monospacedDigit()
                        if let caption = face.caption {
                            Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .fixedSize()
                } else if case .countdown(let ends) = face.clock {
                    Countdown(ends: ends).font(.title2.bold()).frame(maxWidth: 72, alignment: .trailing)
                }
            }
            if case .elapsed(let since) = face.clock {
                ZoneBar(lit: face.zone)
                HStack(spacing: 8) {
                    if let harder = face.harder { HarderMarker(text: harder) }
                    Spacer(minLength: 8)
                    Elapsed(since: since).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        // The banner has about 160 points of height: the largest accessibility sizes would be cut off.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// Under the island when it is held: what the number above is (the number itself is drawn once, in the trailing
/// corner), the elapsed time, the ceiling marker and the caveats. Inset from the island's rounded bottom corners.
private struct ExpandedDetail: View {
    let face: IslandFace

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(face.detail).font(.subheadline).lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                if case .elapsed(let since) = face.clock {
                    Spacer(minLength: 8)
                    Elapsed(since: since).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: 72, alignment: .trailing)
                }
            }
            if let harder = face.harder { HarderMarker(text: harder) }
            if let footnote = face.footnote {
                Text(footnote).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

/// The live screen's ceiling marker: the same sentence and symbol (IslandFace), never shortened.
private struct HarderMarker: View {
    let text: String

    var body: some View {
        Label(text, systemImage: IslandFace.harderSymbol)
            .font(.caption.weight(.semibold)).foregroundStyle(.orange).lineLimit(1).minimumScaleFactor(0.8)
    }
}

/// The current zone's colour; grey when there is no current reading.
private struct ZoneDot: View {
    let zone: Zone?

    var body: some View {
        Circle().fill(zone.map(ZoneStyle.color) ?? Color.secondary).frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

/// Five segments, lowest zone first, the current one lit. Nothing is lit without a current reading.
private struct ZoneBar: View {
    let lit: Zone?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Zone.allCases, id: \.self) { zone in
                Capsule().fill(ZoneStyle.color(zone).opacity(zone == lit ? 1 : 0.25))
                    .frame(height: zone == lit ? 6 : 4)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// The rest countdown, ticking by itself; 0:00 once the end has passed. VoiceOver reads the time: on iOS 18 and
/// later after "Rest time left", before that the time alone (a plain label would replace the time).
private struct Countdown: View {
    let ends: Date

    var body: some View {
        Text(timerInterval: min(ends, Date.now)...ends, countsDown: true)
            .monospacedDigit().multilineTextAlignment(.trailing)
            .modifier(RestTimeLabel())
    }
}

private struct RestTimeLabel: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.accessibilityLabel { time in
                Text("Rest time left")
                time
            }
        } else {
            content
        }
    }
}

/// The workout's elapsed time, ticking by itself.
private struct Elapsed: View {
    let since: Date

    var body: some View {
        Text(since, style: .timer).monospacedDigit().multilineTextAlignment(.trailing)
    }
}
