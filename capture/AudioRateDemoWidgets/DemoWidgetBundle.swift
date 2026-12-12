// The widget extension's entry point: one Live Activity, no home-screen widgets.
import SwiftUI
import WidgetKit

@main
struct DemoWidgetBundle: WidgetBundle {
    var body: some Widget {
        DemoActivityWidget()
    }
}
