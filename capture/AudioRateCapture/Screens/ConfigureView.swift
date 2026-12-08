import SwiftUI
import AudioRateCore

/// C3: Session → Strap → Checks in one scroll. A section folds to its summary when it turns green and
/// can be reopened; the one that needs you is open. Record is pinned at the bottom and says what's missing.
struct ConfigureView: View {
    @ObservedObject var vm: CaptureViewModel
    @State private var reopened: Set<Sec> = []
    @State private var showReadbacks = false
    @FocusState private var codeFocused: Bool
    enum Sec: Hashable { case session, strap, checks }

    private var sessionDone: Bool { vm.sessionConfirmed && vm.sessionValid }
    private func done(_ s: Sec) -> Bool {
        switch s { case .session: return sessionDone; case .strap: return vm.strapDone; case .checks: return vm.checksDone }
    }
    private var firstOpen: Sec? { [Sec.session, .strap, .checks].first { !done($0) } }
    private func expanded(_ s: Sec) -> Bool { reopened.contains(s) || firstOpen == s }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    section(.session, title: "Session", summary: "\(vm.setup.participantCode) · role \(vm.setup.phoneRole.rawValue) · \(vm.setup.placement.rawValue.replacingOccurrences(of: "_", with: " "))") { sessionBody }
                    section(.strap, title: "Strap", summary: strapSummary) { StrapPanel(vm: vm, allowSkip: true) }
                        .opacity(sessionDone ? 1 : 0.5)
                    section(.checks, title: "Checks", summary: checksSummary) { checksBody }
                        .opacity(sessionDone && vm.strapDone ? 1 : 0.5)
                }
                .padding(16)
            }
            .background(CaptureStyle.background)
            .tint(CaptureStyle.accent)
            .safeAreaInset(edge: .bottom) { recordBar }
            .navigationTitle("New session").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { vm.cancelConfigure() } } }
            .onChange(of: vm.setup) { _, _ in vm.setupChanged(); reopened.remove(.session) }
            .onChange(of: vm.phase) { _, p in if p == .blocked { showReadbacks = true } }
            .onAppear { codeFocused = vm.setup.participantCode.isEmpty }
        }
    }

    // MARK: Section chrome

    private func section<Content: View>(_ s: Sec, title: String, summary: String, @ViewBuilder content: () -> Content) -> some View {
        let isDone = done(s), isOpen = expanded(s)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation { if reopened.contains(s) { reopened.remove(s) } else if isDone { reopened.insert(s) } }
            } label: {
                HStack {
                    Image(systemName: isDone ? "checkmark.circle.fill" : (isOpen ? "circle.inset.filled" : "circle"))
                        .foregroundStyle(isDone ? .green : (isOpen ? CaptureStyle.accent : .secondary))
                    Text(title).font(.headline.weight(.semibold))
                    Spacer()
                    if isDone && !isOpen { Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    if isDone { Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(isDone ? "done: \(summary)" : "to do")")
            if isOpen { content() }
        }
        .padding(16)
        .background(CaptureStyle.card, in: RoundedRectangle(cornerRadius: CaptureStyle.radius))
        .overlay {
            RoundedRectangle(cornerRadius: CaptureStyle.radius)
                .strokeBorder(isOpen && !isDone ? CaptureStyle.accent.opacity(0.55) : .clear)
                .allowsHitTesting(false)
        }
    }

    // MARK: Session

    private var sessionBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Participant code: TEST or Pxx", text: $vm.setup.participantCode)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled().keyboardType(.asciiCapable)
                    .focused($codeFocused)
                    .textFieldStyle(.roundedBorder)
                Image(systemName: codeOK ? "checkmark.circle.fill" : "circle").foregroundStyle(codeOK ? .green : .secondary)
            }
            Picker("Phone role", selection: $vm.setup.phoneRole) { ForEach(PhoneRole.allCases, id: \.self) { Text("Role \($0.rawValue)").tag($0) } }
                .pickerStyle(.segmented)
            LabeledContent("Microphone") {
                Picker("Microphone", selection: $vm.setup.microphone) {
                    ForEach(SessionMicrophone.allCases, id: \.self) { mic in Text(mic.rawValue).tag(mic) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            Text("For an AirPods side test, use Verify mic and Voice Memos.")
                .font(.caption).foregroundStyle(.secondary)
            if vm.setup.microphone == .iPhone {
                Picker("Placement", selection: $vm.setup.placement) {
                    ForEach(vm.setup.microphone.placements, id: \.self) { placement in
                        Label(placementName(placement), systemImage: placementIcon(placement)).tag(placement)
                    }
                }
                .pickerStyle(.segmented)
            }
            HStack {
                TextField("Distance cm (optional)", value: $vm.setup.distanceCm, format: .number).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                TextField("Initials", text: $vm.setup.experimenter).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder).frame(width: 90)
            }
            TextField("Note (optional)", text: $vm.setup.note).textFieldStyle(.roundedBorder)
            ForEach(visibleProblems, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
            Button { codeFocused = false; vm.confirmSession() } label: { Text("Continue").frame(maxWidth: .infinity, minHeight: 36) }
                .buttonStyle(.borderedProminent).disabled(!vm.sessionValid)
        }
    }

    /// Only complain about a field once it has content; an empty form isn't an error, Continue just stays off.
    private var visibleProblems: [String] {
        vm.setup.validate().filter { p in
            if p.hasPrefix("participant") { return !vm.setup.participantCode.isEmpty }
            if p.hasPrefix("experimenter") { return !vm.setup.experimenter.isEmpty }
            return true
        }
    }

    private var codeOK: Bool { !vm.setup.validate().contains("participant code must be TEST or Pxx") }
    private func placementName(_ p: Placement) -> String { ["boom": "boom", "earpods": "EarPods", "handlebar_mount": "mount", "pocket": "pocket", "desk": "desk"][p.rawValue] ?? p.rawValue }
    private func placementIcon(_ p: Placement) -> String {
        switch p { case .boom: return "mic"; case .earpods: return "earpods"; case .handlebarMount: return "bicycle"; case .pocket: return "iphone"; case .desk: return "table.furniture" }
    }

    // MARK: Strap

    private var strapSummary: String {
        if vm.strapSkipped && vm.isTestSession && vm.strapState != .ready { return "skipped (TEST)" }
        return "\(vm.lastStrapId ?? "H10") · \(vm.strapHR.map { "\($0) bpm" } ?? "—") · RR ✓"
    }

    // MARK: Checks

    private var checksSummary: String {
        (vm.readbacks.map(ReadbacksTable.oneLine) ?? "") + " · all checks pass"
    }

    @ViewBuilder private var checksBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch vm.phase {
            case .idle:
                Text(sessionDone && vm.strapDone ? "Starting the readbacks…" : "Runs on its own once Session and Strap are done.")
                    .font(.callout).foregroundStyle(.secondary)
            case .configuring:
                HStack { ProgressView(); Text("Running the readbacks…").foregroundStyle(.secondary) }
            case .blocked:
                ForEach(vm.faults, id: \.code) { Text($0.message).font(.callout).foregroundStyle(.red) }
                if let e = vm.errorText, vm.faults.isEmpty { Text(e).font(.callout).foregroundStyle(.red) }
                if let r = vm.readbacks { ReadbacksTable(r: r) }
                Button("Run the checks again") { vm.retryChecks() }.buttonStyle(.bordered)
            default:
                if let r = vm.readbacks {
                    Button { withAnimation { showReadbacks.toggle() } } label: {
                        HStack { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                 Text(ReadbacksTable.oneLine(r)).font(.callout); Spacer()
                                 Image(systemName: showReadbacks ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(.secondary) }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if showReadbacks { ReadbacksTable(r: r) }
                }
                ForEach(vm.preflight.filter { $0.id != "readbacks" && $0.id != "bluetooth" && $0.id != "reference" }, id: \.id) { item in
                    HStack(alignment: .top) {
                        Image(systemName: item.state == .pass ? "checkmark.circle.fill" : item.state == .warn ? "exclamationmark.triangle.fill" : "xmark.circle.fill")
                            .foregroundStyle(item.state == .pass ? .green : item.state == .warn ? .orange : .red)
                        Text(item.title).font(.callout); Spacer()
                        Text(item.detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
                Toggle("Other Bluetooth clients are off (ThinkPad)", isOn: $vm.otherBluetoothOff)
                Toggle("reference.wav is ready on the external speaker", isOn: $vm.referenceReady)
            }
        }
    }

    // MARK: Pinned Record bar

    private var recordBar: some View {
        VStack(spacing: 6) {
            Button { vm.record() } label: {
                Label(RecordReadiness.label(vm.recordMissing), systemImage: "record.circle")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent).tint(.red)
            .disabled(!vm.canStartRecording)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }
}
