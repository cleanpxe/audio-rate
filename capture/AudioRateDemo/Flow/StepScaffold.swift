// The frame every walkthrough step shares: a progress bar across the top, *Back* where DemoFlow allows it (before
// recording only), the title, the step's content and at most one primary button. Also the 15-second tap-to-count round
// and the keyboard-free number entry the count screens use. Nothing here makes a sound or a haptic.
import SwiftUI
import UIKit
import AudioRateCore

struct PrimaryAction {
    let title: String
    var enabled = true
    let id: String
    /// The press shows at once and the button stays disabled, with a spinner after about 0.3 s, until the action ends
    /// (BusyWideButton). For actions that are not instant.
    var busy = false
    let action: () -> Void
}

struct StepScaffold<Content: View>: View {
    @ObservedObject var flow: FlowModel
    let step: DemoStep
    let title: String
    let id: String
    var primary: PrimaryAction?
    /// Secondary controls below the primary button (Skip, hold to stop).
    var footer: AnyView?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if flow.canGoBack(from: step) {
                    Button { flow.goBack() } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .accessibilityIdentifier("demo.nav.back")
                }
                ProgressView(value: DemoFlow.progress(at: step, setup: flow.setup))
                    .accessibilityLabel("Progress")
                    .accessibilityIdentifier("demo.nav.progress")
            }
            .padding(.horizontal)
            .padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(title).font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("demo.\(id).title")
                    content
                    if let primary {
                        Group {
                            if primary.busy {
                                BusyWideButton(title: primary.title, enabled: primary.enabled) { primary.action() }
                            } else {
                                WideButton(title: primary.title, enabled: primary.enabled, action: primary.action)
                            }
                        }
                        .accessibilityIdentifier(primary.id)
                    }
                    if let footer { footer }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// A 15 s pulse count round (DEBUG: `-demoSpeed` makes it faster): a start button, then a large *Tap each beat* button,
/// the running tally and the seconds left. The round (TapRound) starts at the instant the tap button is on screen, and
/// the tally and the countdown share that start; each tap is timed by its own touch time on the same monotonic clock
/// (system uptime), so a tap made while the app was busy still counts as the beat it was. Each COUNTED tap pulses the
/// button (brighter and scaled to 0.96 for about 120 ms; brighter only with Reduce Motion) and flashes the tally; an
/// ignored tap (a double touch, or outside the round) shows nothing. Visual only: no sound, no haptic. It records
/// nothing itself; `onStart` lets the caller mark the interval: it is called once per round, when the round begins
/// (the tap button is on screen, not the Start press; also after "Count again"), one main-queue turn after that
/// instant, so the caller's mark and the round's first accepted tap lie within that turn of each other. The countdown
/// runs in the view's own `.task`, so it is cancelled when the view goes away; `onDone` receives the session token it
/// started under (DemoFlow.acceptsCallback) and the tally, a moment (`deliveryGraceNs`) after the 15 s, so a touch
/// that landed inside the round but is handed over late still counts. After `onDone` the view shows nothing; the
/// caller shows the +/- entry. Give it a new `.id` to run it again.
/// Away from the screen: while a session records, the app keeps running in the background, so the round ends on time
/// and `onDone` goes out as usual. With no session recording (the pulse check, after the stop) the app can be
/// suspended: the countdown is read from the uptime clock again on return, and that clock does not run while the
/// device is asleep. So a round that was away with the device awake for its 15 s ends on return, and one that slept
/// resumes with the time it had left; it is never restarted.
struct CountTimer: View {
    /// Identifier prefix, e.g. "demo.counts" gives demo.counts.start, .tap, .tally and .left.
    let id: String
    /// The session this round belongs to (FlowModel.sessionToken).
    let token: Int
    var startTitle = "Start the 15-second count"
    /// Starts as soon as it appears ("Count again").
    var autoStart = false
    /// The round began (see above). Never called for a round that did not reach the screen.
    var onStart: () -> Void = {}
    let onDone: (_ token: Int, _ tally: TapTally) -> Void

    /// Start was pressed (or autoStart): the tap screen is shown.
    @State private var started = false
    /// Set when the tap button reaches the screen; nil until then.
    @State private var round: TapRound?
    /// Uptime of the last countdown refresh.
    @State private var now = ProcessInfo.processInfo.systemUptime
    /// `onDone` has been called: the round takes no more touches.
    @State private var finished = false
    /// After the 15 s the view keeps taking touches this long before it reports the tally: a touch made in the last
    /// instant can be handed over after the countdown's own turn. Real time, not scaled by `-demoSpeed`.
    private static var deliveryGraceNs: UInt64 { 150_000_000 }
    /// On for about 120 ms after each COUNTED tap: the button and the tally pulse. Set only where the tally grows.
    @State private var flash = false
    @State private var flashID = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            if started, !finished {
                let count = round?.tally.count ?? 0
                Text("\(count)")
                    .font(.system(size: 72, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(flash ? Color.blue : Color.primary)
                    .scaleEffect(flash && !reduceMotion ? 1.12 : 1)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Taps: \(count)")
                    .accessibilityIdentifier("\(id).tally")
                Text("\(DemoFlow.clock((round?.remainingS(atUptime: now) ?? DemoFlow.countIntervalS).rounded(.up))) left")
                    .font(.title2.bold()).monospacedDigit()
                    .accessibilityIdentifier("\(id).left")
                ZStack {
                    Circle().fill(Color.blue)
                    Text("Tap each beat")
                        .font(.title.bold())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.5)
                        .padding(24)
                    TapPad(onScreen: began, onTouch: tap)
                }
                .brightness(flash ? 0.18 : 0)
                .scaleEffect(flash && !reduceMotion ? 0.96 : 1)
                .frame(maxWidth: 300)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Tap for each heartbeat")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { tap(atUptime: ProcessInfo.processInfo.systemUptime) }
                .accessibilityIdentifier("\(id).tap")
            } else if !started, !autoStart {
                BusyWideButton(title: startTitle) { start() }
                    .accessibilityIdentifier("\(id).start")
            }
        }
        .task(id: round?.startS) { await run() }
        .onAppear { if autoStart, !started { start() } }
    }

    /// Shows the tap button. The round does not start here: it starts when the button is on screen (`began`).
    private func start() {
        started = true
    }

    /// The tap button came on screen at uptime `t`: the round, its tally and its clock start at `t`. TapPad calls this
    /// one main-queue turn later (never inside a view update), and `onStart` goes out in the same turn, once: a second
    /// call finds the round already set.
    private func began(atUptime t: Double) {
        guard round == nil, !finished else { return }
        round = TapRound(startS: t, speed: DebugOptions.speed)
        now = max(t, ProcessInfo.processInfo.systemUptime)
        onStart()
    }

    /// The feedback comes from the same call that grows the tally, so a pulse always means "this one counted". It never
    /// blocks the next tap: nothing is disabled, and a new counted tap restarts the pulse. Touches are taken until
    /// `onDone` has been called (`finished`); TapRound refuses any touch stamped at or after the round's end.
    private func tap(atUptime t: Double) {
        guard !finished, round != nil, round?.tap(atUptime: t) == true else { return }
        flashID += 1
        let mine = flashID
        withAnimation(.easeOut(duration: 0.05)) { flash = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard mine == flashID else { return }
            withAnimation(.easeIn(duration: 0.08)) { flash = false }
        }
    }

    /// Cancelled with the view (or a restart); a cancelled round never calls onDone.
    private func run() async {
        guard let round else { return }
        let mine = token
        while true {
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
            now = ProcessInfo.processInfo.systemUptime
            if round.isOver(atUptime: now) { break }
        }
        // The clock ran out. Touches that landed before the end may still be waiting behind this turn: keep taking
        // them (each by its own touch time) for a moment before the tally is reported.
        do { try await Task.sleep(nanoseconds: Self.deliveryGraceNs) } catch { return }
        guard !Task.isCancelled, let done = self.round else { return }
        finished = true
        onDone(mine, done.tally)
    }
}

/// The touch surface of the tap button. A plain UIView with a touch-down recognizer: it reports the uptime at which it
/// entered the window (the round's start; taken in `didMoveToWindow` and reported on the next main-queue turn, because
/// that method can run inside a SwiftUI view update, where state must not be set) and each touch's own timestamp
/// (UITouch.timestamp, system uptime), the moment the finger landed, even when the touch is handed over late. Touches
/// count only inside the circle. A gesture recognizer sees the touch at once, also inside a scroll view that delays
/// touches to its content. No sound, no haptic.
private struct TapPad: UIViewRepresentable {
    let onScreen: (Double) -> Void
    let onTouch: (Double) -> Void

    func makeUIView(context: Context) -> TapPadView {
        let view = TapPadView()
        update(view)
        return view
    }

    func updateUIView(_ view: TapPadView, context: Context) { update(view) }

    private func update(_ view: TapPadView) {
        view.onScreen = onScreen
        view.recognizer.onDown = onTouch
    }
}

private final class TapPadView: UIView, UIGestureRecognizerDelegate {
    var onScreen: (Double) -> Void = { _ in }
    let recognizer = TouchDownRecognizer()
    private var reported = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        recognizer.delegate = self
        addGestureRecognizer(recognizer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !reported else { return }
        let t = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [weak self] in
            // Gone again before the turn came (the step was left at once): no round, nothing reported.
            guard let self, self.window != nil, !self.reported else { return }
            self.reported = true
            self.onScreen(t)
        }
    }

    /// Only the circle is the button.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let r = min(bounds.width, bounds.height) / 2
        return hypot(point.x - bounds.midX, point.y - bounds.midY) <= r
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// Reports every touch-down with its own timestamp. It is discrete and recognizes at touch-down, so it is reset at
/// once and ready for the next touch however the last one ended.
private final class TouchDownRecognizer: UIGestureRecognizer {
    var onDown: (Double) -> Void = { _ in }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { onDown(touch.timestamp) }
        state = .recognized
    }
}

/// A large number with − and + around it: entry without the keyboard (keyboard clicks would land in the recording).
/// `value` nil shows `unsetText` (the rating before it is set).
struct NumberStepper: View {
    let value: Int?
    let range: ClosedRange<Int>
    /// Identifier prefix: <id>.minus, <id>.value, <id>.plus.
    let id: String
    let label: String
    var unsetText = "Not set"
    let step: (Int) -> Void

    var body: some View {
        HStack(spacing: 16) {
            Button { step(-1) } label: {
                Image(systemName: "minus").font(.title.bold()).frame(width: 56, height: 56)
            }
            .buttonStyle(.bordered)
            .disabled(value.map { $0 <= range.lowerBound } ?? true)
            .accessibilityLabel("One less")
            .accessibilityIdentifier("\(id).minus")
            Group {
                if let value {
                    Text("\(value)").font(.system(size: 56, weight: .bold, design: .rounded)).monospacedDigit()
                } else {
                    Text(unsetText).font(.headline).foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 90, minHeight: 56)
            .accessibilityLabel(value.map { "\(label): \($0)" } ?? unsetText)
            .accessibilityIdentifier("\(id).value")
            Button { step(1) } label: {
                Image(systemName: "plus").font(.title.bold()).frame(width: 56, height: 56)
            }
            .buttonStyle(.bordered)
            .disabled(value.map { $0 >= range.upperBound } ?? false)
            .accessibilityLabel("One more")
            .accessibilityIdentifier("\(id).plus")
        }
        .frame(maxWidth: .infinity)
    }
}
