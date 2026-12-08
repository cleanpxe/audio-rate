import SwiftUI
import AudioRateCore

/// Root: the home (H3) with the configure sheet (C3), or the recording screen while recording.
struct ContentView: View {
    @StateObject private var vm = CaptureViewModel()

    var body: some View {
        if vm.phase == .recording {
            RecordingScreen(vm: vm)
        } else {
            HomeView(vm: vm)
        }
    }
}
