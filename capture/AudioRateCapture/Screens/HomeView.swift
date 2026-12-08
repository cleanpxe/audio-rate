import SwiftUI
import AudioRateCore

/// H3: New session, the strap at a glance, and the bundles still on the phone (DMP §2: copy off, then delete).
struct HomeView: View {
    @ObservedObject var vm: CaptureViewModel
    @State private var showSettings = false
    @State private var pendingDelete: BundleSummary?
    @State private var confirmDeleteCopied = false
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var confirmDeleteSelected = false
    @State private var showPretest = false
    @State private var showMicVerification = false

    private var copied: [BundleSummary] { vm.bundles.filter { vm.exported.contains($0.folder) } }
    private var selectedNotCopied: Int { vm.bundles.filter { selected.contains($0.folder) && !vm.exported.contains($0.folder) }.count }

    var body: some View {
        NavigationStack {
            alerts(sheets(list
                .navigationTitle("AudioRate")
                .tint(CaptureStyle.accent)
                .toolbar { toolbar }
                .refreshable { vm.refreshBundles() }
                .onAppear(perform: appeared)))
        }
    }

    // MARK: List

    private var list: some View {
        List {
            if !selecting { topSections }
            if let err = vm.errorText, vm.phase == .stopped, !selecting {
                Section("Last recording") { Text(err).foregroundStyle(.red).font(.callout) }
            }
            Section {
                if vm.bundles.isEmpty { Text("No bundles on this phone.").foregroundStyle(.secondary) }
                ForEach(vm.bundles) { b in bundleRow(b) }
            } header: {
                Text("On this phone")
            } footer: {
                footer
            }
        }
    }

    @ViewBuilder private var topSections: some View {
        Section {
            Button { vm.newSession() } label: {
                HStack(spacing: 14) {
                    Image(systemName: "record.circle").font(.title2)
                    Text("New session").font(.title3.weight(.bold))
                    Spacer()
                    Image(systemName: "arrow.right").font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(20)
                .frame(minHeight: 76)
                .background(CaptureStyle.sessionGradient, in: RoundedRectangle(cornerRadius: CaptureStyle.radius))
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        Section {
            Button { showSettings = true } label: { strapRow }.buttonStyle(.plain)
            Button { showMicVerification = true } label: {
                Label("Verify mic", systemImage: "mic.badge.plus")
            }
            .disabled(vm.phase == .recording || vm.configureOpen)
            Button { showPretest = true } label: {
                Label("Mic pretest and gain sweep", systemImage: "waveform.badge.magnifyingglass")
            }
            .disabled(vm.phase == .recording || vm.configureOpen)
        } header: {
            Text("Equipment")
        }
    }

    private func bundleRow(_ b: BundleSummary) -> some View {
        let isOn = selected.contains(b.folder)
        return Button {
            if selecting { toggle(b.folder) } else { vm.detailBundle = b }
        } label: {
            HStack(spacing: 10) {
                if selecting {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                }
                row(b)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selecting && isOn ? .isSelected : [])
        .swipeActions { if !selecting { Button("Delete", role: .destructive) { pendingDelete = b } } }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Copy each bundle to the encrypted drive the same day, then delete it here (Data Management Plan §2).")
            if !copied.isEmpty && !selecting {
                Button(role: .destructive) { confirmDeleteCopied = true } label: {
                    Label("Delete \(copied.count) copied bundle\(copied.count == 1 ? "" : "s")", systemImage: "trash")
                }
            }
        }
    }

    // MARK: Toolbar (Select mode = the checker)

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if !vm.bundles.isEmpty {
                Button(selecting ? "Done" : "Select") { withAnimation { selecting.toggle(); selected.removeAll() } }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if !selecting {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Strap and debug settings")
            }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            if selecting {
                selectMenu
                Spacer()
                Button(role: .destructive) { confirmDeleteSelected = true } label: {
                    Text(selected.isEmpty ? "Delete" : "Delete \(selected.count)")
                }
                .tint(.red)
                .disabled(selected.isEmpty)
            }
        }
    }

    private var selectMenu: some View {
        Menu("Select…") {
            Button("All TEST bundles") { select { $0.participantCode == "TEST" } }
            Button("All copied") { select { vm.exported.contains($0.folder) } }
            Button("Blocked and empty") { select { $0.status == .blocked || $0.status == .empty } }
            Button("Everything") { select { _ in true } }
            Button("None") { selected.removeAll() }
        }
    }

    private func select(_ keep: (BundleSummary) -> Bool) { selected = Set(vm.bundles.filter(keep).map(\.folder)) }

    private func toggle(_ folder: String) {
        if selected.contains(folder) { selected.remove(folder) } else { selected.insert(folder) }
    }

    // MARK: Sheets and alerts

    private func sheets<V: View>(_ v: V) -> some View {
        v.sheet(isPresented: Binding(get: { vm.configureOpen && vm.phase != .recording },
                                     set: { if !$0 { vm.cancelConfigure() } })) {
            ConfigureView(vm: vm).interactiveDismissDisabled(vm.phase == .configuring)
        }
        .sheet(item: $vm.detailBundle) { b in BundleDetailView(vm: vm, bundle: b) }
        .sheet(isPresented: $showSettings) { SettingsView(vm: vm) }
        .sheet(isPresented: $showPretest) { MicPretestView() }
        .sheet(isPresented: $showMicVerification) { MicVerificationView() }
    }

    private func alerts<V: View>(_ v: V) -> some View {
        v.alert(pendingDelete.map { "Delete \($0.folder)?" } ?? "",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                presenting: pendingDelete) { b in
            Button("Delete", role: .destructive) { vm.delete(b) }
            Button("Cancel", role: .cancel) {}
        } message: { b in
            Text(vm.exported.contains(b.folder) ? "It is marked as copied off the phone." : "It is NOT marked as copied. This deletes the only copy.")
        }
        .alert("Delete \(selected.count) bundle\(selected.count == 1 ? "" : "s")?", isPresented: $confirmDeleteSelected) {
            Button("Delete \(selected.count)", role: .destructive) { vm.deleteMany(selected); selected.removeAll(); selecting = false }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(selectedNotCopied == 0 ? "All of them are marked as copied off the phone."
                 : "\(selectedNotCopied) of them \(selectedNotCopied == 1 ? "is" : "are") NOT marked as copied. Deleting removes the only copy.")
        }
        .alert("Delete \(copied.count) copied bundle\(copied.count == 1 ? "" : "s")?", isPresented: $confirmDeleteCopied) {
            Button("Delete", role: .destructive) { vm.deleteCopied() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Only bundles marked as copied are deleted.") }
    }

    private func appeared() {
        vm.refreshBundles()
        #if DEBUG
        // Screenshot aids for the simulator (no taps available there).
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uiPreviewRecording") { vm.previewRecording() }
        if args.contains("-uiPreviewSelectTests") { selecting = true; select { $0.participantCode == "TEST" } }
        if args.contains("-uiPreviewConfigure") && !vm.configureOpen {
            vm.newSession()
            if let i = args.firstIndex(of: "-uiPreviewCode"), i + 1 < args.count { vm.setup.participantCode = args[i + 1] }
        }
        #endif
    }

    // MARK: Rows

    private var strapRow: some View {
        let ready = vm.strapState == .ready
        return HStack {
            Image(systemName: "heart.fill").foregroundStyle(ready ? .red : .secondary)
            Text(ready ? "Polar H10 · \(vm.strapHR.map { "\($0) bpm" } ?? "…")\(vm.strapSignalGood ? "" : " · no RR yet")" : "Polar H10 not connected")
                .font(.callout)
            Spacer()
            Text(ready ? "ready" : "connect").font(.caption.weight(.semibold)).foregroundStyle(ready ? .green : .accentColor)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityLabel(ready ? "Strap ready, open strap settings" : "Strap not connected, open strap settings")
    }

    private func row(_ b: BundleSummary) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(b.participantCode) · \(Fmt.when(b))").font(.callout.weight(.medium))
                Text([b.durationS.map { Fmt.mmss($0) }, Fmt.size(b.sizeBytes), b.aborted ? "aborted" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            badge(b)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func badge(_ b: BundleSummary) -> some View {
        let (text, color): (String, Color) = {
            switch b.status {
            case .complete: return vm.exported.contains(b.folder) ? ("copied ✓", .green) : ("not copied", .orange)
            case .blocked: return ("blocked", .red)
            case .incomplete: return ("incomplete", .orange)
            case .empty: return ("empty", .secondary)
            }
        }()
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
    }
}

struct BundleDetailView: View {
    @ObservedObject var vm: CaptureViewModel
    let bundle: BundleSummary
    @Environment(\.dismiss) private var dismiss
    @State private var sharing = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    line("Status", bundle.status.rawValue + (bundle.aborted ? " · aborted" : ""))
                    line("Participant", bundle.participantCode)
                    line("Recorded", Fmt.when(bundle))
                    if let d = bundle.durationS { line("Duration", Fmt.mmss(d)) }
                    if let e = bundle.events { line("Events", "\(e)") }
                    line("Strap", bundle.hasStrap ? "yes" : "no")
                    line("Size", Fmt.size(bundle.sizeBytes))
                }
                if vm.isLatest(bundle) { latest }
                Section {
                    Button { sharing = true } label: { Label("Share (AirDrop to the encrypted drive)", systemImage: "square.and.arrow.up") }
                    Toggle("Copied off the phone", isOn: Binding(get: { vm.exported.contains(bundle.folder) }, set: { vm.setExported(bundle.folder, $0) }))
                } footer: { Text("Marked automatically when a share completes. Copying via Finder can't be detected — mark it by hand.") }
                Section {
                    Button("Delete from this phone", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle(bundle.folder).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $sharing) {
                ShareSheet(url: bundle.url) { completed in if completed { vm.setExported(bundle.folder, true) } }
            }
            .alert("Delete \(bundle.folder)?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { vm.delete(bundle); dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(vm.exported.contains(bundle.folder) ? "It is marked as copied off the phone." : "It is NOT marked as copied. This deletes the only copy.")
            }
        }
    }

    @ViewBuilder private var latest: some View {
        if let s = vm.summary {
            Section("Audio") {
                line("Frames", "\(s.framesWritten)"); line("Buffers / dropouts", "\(s.buffers) / \(s.dropouts)"); line("Clipped samples", "\(s.clippedSamples)")
            }
        }
        if let i = vm.imu {
            Section("IMU") {
                line("Acc", String(format: "%d · %.1f Hz · %d dropouts", i.acc.count, i.acc.achievedHz, i.acc.dropouts))
                line("Gyr", String(format: "%d · %.1f Hz · %d dropouts", i.gyr.count, i.gyr.achievedHz, i.gyr.dropouts))
            }
        }
        if let st = vm.strapSummary {
            Section("Strap") {
                line("RR", "\(st.rr.packets) packets · \(st.rr.packetsWithRr) with RR")
                line("ECG / ACC", "\(st.ecgStats.samples) / \(st.accStats.samples) samples")
                line("Disconnects", "\(st.disconnects)")
            }
        }
    }

    private func line(_ k: String, _ v: String) -> some View {
        HStack { Text(k); Spacer(); Text(v).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }.font(.callout)
    }
}

/// ⚙︎: strap management and Debug, moved off the main flow.
struct SettingsView: View {
    @ObservedObject var vm: CaptureViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Strap") { StrapPanel(vm: vm) }
                Section("Bluetooth") {
                    Text(vm.strapBluetooth.isEmpty ? "Seek once to read the Bluetooth state." : vm.strapBluetooth).font(.callout)
                }
                Section("Debug") {
                    Toggle("Force wrong session mode (must block)", isOn: $vm.forceWrongMode)
                    HStack {
                        TextField("Connect strap by ID", text: $vm.manualStrapId).textInputAutocapitalization(.characters).autocorrectionDisabled()
                        Button("Connect") { vm.connectStrap(id: vm.manualStrapId) }.disabled(vm.manualStrapId.isEmpty || vm.strapState == .ready)
                    }
                    ForEach(Array(vm.strapLog.enumerated()), id: \.offset) { _, l in
                        Text(l).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Section("About") {
                    Text("AudioRate Capture \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").font(.callout)
                    Text("Bundles: Files › AudioRate Capture › sessions").font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { vm.refreshStrapDiagnostics() }
        }
    }
}
