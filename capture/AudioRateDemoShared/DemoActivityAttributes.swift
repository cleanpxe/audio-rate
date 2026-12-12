// The Live Activity's attributes, compiled into the app (which starts and updates the activity) and into the widget
// extension (which draws it). Static data is the session's start only; everything shown is in the content state,
// AudioRateCore's IslandState. No name, no age, no heart rate, no audio.
import ActivityKit
import Foundation
import AudioRateCore

struct DemoActivityAttributes: ActivityAttributes {
    typealias ContentState = IslandState

    var startedAt: Date
}
