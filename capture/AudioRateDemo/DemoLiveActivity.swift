// The session's Live Activity (lock screen and Dynamic Island): started when the rest starts, updated when the phase
// or the reading changes, ended at once when the session stops. One activity at a time, on the main actor, after the
// reading has been published; nothing here is on the recording path. No push token (nothing goes over the network),
// no alert configuration (no sound, no vibration). When Live Activities are off for the app or unsupported, every
// call does nothing and the app says nothing. What is shown and when it is sent again: AudioRateCore IslandMapping.
import ActivityKit
import Foundation
import os
import UIKit
import AudioRateCore

@MainActor
final class DemoLiveActivity {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AudioRateDemo", category: "LiveActivity")

    private var activity: Activity<DemoActivityAttributes>?
    private var lastSent: IslandState?
    private var lastSentAt = Date.distantPast
    /// The calls to the system run one after another, in the order they were made.
    private var pending: Task<Void, Never>?
    /// Background time held while the activity is being ended.
    private var endHold = UIBackgroundTaskIdentifier.invalid

    /// An activity left by a run that was killed mid-session would stay on the lock screen (stale, with no number)
    /// for hours: remove it at launch.
    init() {
        for old in Activity<DemoActivityAttributes>.activities {
            Self.log.info("ending an activity left by an earlier run: \(old.id, privacy: .public)")
            enqueue { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// At the start of the rest. A refusal (Live Activities off, too many activities, the app not in front) is logged
    /// and otherwise ignored.
    func start(startedAt: Date, state: IslandState) {
        end()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            Self.log.info("live activities are off or unsupported: none started")
            return
        }
        do {
            let a = try Activity.request(attributes: DemoActivityAttributes(startedAt: startedAt),
                                         content: content(state), pushType: nil)
            activity = a
            lastSent = state
            lastSentAt = Date()
            Self.log.info("requested \(a.id, privacy: .public) phase \(state.phase.rawValue, privacy: .public)")
        } catch {
            Self.log.error("request failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Call as often as wanted (IslandMapping.shouldSend): a new phase is sent at once; otherwise updates are at
    /// least 1 s apart, a changed state then goes out, and an unchanged one every 10 s (so the stale date keeps
    /// moving while the app runs). `force` sends regardless (the app is about to leave the screen).
    func update(_ state: IslandState, force: Bool = false) {
        guard let activity else { return }
        let now = Date()
        guard force || IslandMapping.shouldSend(state, last: lastSent, sinceLastS: now.timeIntervalSince(lastSentAt))
        else { return }
        lastSent = state
        lastSentAt = now
        let content = content(state)
        Self.log.debug("update phase \(state.phase.rawValue, privacy: .public) percent \(state.percent ?? -1, privacy: .private)")
        enqueue { await activity.update(content) }
    }

    /// The session ended: the activity leaves the lock screen and the island at once. Asks for background time,
    /// because a session can end while the app is away (a call, EarPods unplugged, the automatic stop) and the app
    /// may be suspended as soon as the audio has stopped.
    func end() {
        guard let activity else { return }
        self.activity = nil
        lastSent = nil
        lastSentAt = .distantPast
        if endHold == .invalid {
            endHold = UIApplication.shared.beginBackgroundTask(withName: "end live activity") { [weak self] in
                MainActor.assumeIsolated { self?.releaseEndHold() }
            }
        }
        Self.log.info("ending \(activity.id, privacy: .public)")
        enqueue { [weak self] in
            await activity.end(nil, dismissalPolicy: .immediate)
            self?.releaseEndHold()
        }
    }

    private func releaseEndHold() {
        guard endHold != .invalid else { return }
        UIApplication.shared.endBackgroundTask(endHold)
        endHold = .invalid
    }

    private func content(_ state: IslandState) -> ActivityContent<IslandState> {
        ActivityContent(state: state, staleDate: Date().addingTimeInterval(IslandMapping.staleAfterS))
    }

    private func enqueue(_ call: @escaping @MainActor () async -> Void) {
        let before = pending
        pending = Task { @MainActor in
            await before?.value
            await call()
        }
    }
}
