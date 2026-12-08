import SwiftUI
import AudioRateCore

/// The recording screen: B3 (each step's actions live in its card) inside the B1 layout
/// (thin graphs on top, the runbook timeline in the middle, every action in the thumb zone).
struct RecordingScreen: View {
    @ObservedObject var vm: CaptureViewModel
    @AppStorage("graphs_expanded") private var graphsExpanded = false
    @State private var noteText = ""
    @State private var showNote = false
    @State private var showAbort = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Button { withAnimation { graphsExpanded.toggle() } } label: {
                LiveGraphsView(model: vm.live, compact: !graphsExpanded)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .accessibilityLabel(graphsExpanded ? "Collapse live graphs" : "Expand live graphs")
            timeline
            bottomBar
        }
        .background(Color(.systemBackground))
        .alert("Note", isPresented: $showNote) {
            TextField("what happened", text: $noteText)
            Button("Mark") { vm.markFree("note", note: noteText); noteText = "" }
            Button("Cancel", role: .cancel) { noteText = "" }
        }
        .alert("Abort the session?", isPresented: $showAbort) {
            TextField("reason (stop rule)", text: $noteText)
            Button("Abort", role: .destructive) { vm.abort(note: noteText); noteText = "" }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Recording stops and the bundle is kept, flagged aborted. Nothing is deleted.") }
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Text("\(vm.setup.participantCode) · \(vm.setup.phoneRole.rawValue)").font(.headline)
            Spacer()
            if let hr = vm.strapHR {
                Text("\(hr) bpm\(vm.strapSignalGood ? "" : " · no RR")").font(.caption.monospaced())
                    .foregroundStyle(vm.strapSignalGood ? Color.secondary : Color.orange)
            }
            Text("● " + Self.mmss(Double(vm.elapsedS))).font(.system(.body, design: .monospaced).weight(.semibold)).foregroundStyle(.red)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    // MARK: Timeline

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if !vm.timeline.contains(where: { $0.state == .now }) {
                        startCard.id("now")
                    }
                    ForEach(Array(vm.timeline.enumerated()), id: \.offset) { _, item in
                        switch item.state {
                        case .done:
                            row(icon: "checkmark.circle.fill", color: .green, title: item.title, detail: item.detail, dim: true)
                        case .now:
                            stepCard.id("now")
                        case .upcoming:
                            row(icon: "circle", color: .secondary, title: item.title, detail: nil, dim: true)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .onChange(of: vm.currentStep?.label) { _ in withAnimation { proxy.scrollTo("now", anchor: .center) } }
        }
    }

    private func row(icon: String, color: Color, title: String, detail: String?, dim: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).font(.caption)
            Text(title).foregroundStyle(dim ? .secondary : .primary)
            Spacer()
            if let d = detail { Text(d).font(.caption.monospaced()).foregroundStyle(.secondary) }
        }
        .font(.callout)
    }

    private var startCard: some View {
        card {
            Text("Recording").font(.headline)
            Text("Hold the button below to start the seated rest.").font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var stepCard: some View {
        if let step = vm.currentStep {
            card {
                HStack { Text(step.title).font(.headline); Spacer()
                    if let e = vm.stepElapsed {
                        Text(Self.mmss(e) + (step.plannedS.map { " / " + Self.mmss($0) } ?? ""))
                            .font(.callout.monospaced())
                            .foregroundStyle((step.plannedS.map { e >= $0 } ?? false) ? Color.orange : Color.secondary)
                    }
                }
                Text(step.instruction).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let planned = step.plannedS, let e = vm.stepElapsed {
                    ProgressView(value: min(e / planned, 1)).tint(e >= planned ? .orange : .accentColor)
                }
                switch step.kind {
                case .sync: syncActions
                case .timed where step.rpeFirstDueS != nil: rpeActions
                default: EmptyView()
                }
                if vm.inStages {   // the way out of the stages lives in the stage card (B3), not the bottom bar
                    HoldButton(title: "Last stage → Recovery 1", tint: .indigo, height: 40) { vm.markEndStages() }
                        .padding(.top, 4)
                }
            }
        }
    }

    // B3: the sync step carries Knock and Clap with their heard/felt confirmation (fix 5).
    private var syncActions: some View {
        VStack(spacing: 6) {
            impulseRow(title: "Knock (phone in hand)", pending: vm.knockPending, result: vm.knockCheck, needFelt: true) { vm.markKnock() }
            impulseRow(title: "Clap on the electrodes", pending: vm.clapPending, result: vm.clapCheck, needFelt: false) { vm.markClap() }
            if let k = vm.knockCheck, k.felt == false {
                Text("Heard but not felt — hold the phone and knock its back again.").font(.caption).foregroundStyle(.orange)
            } else if let k = vm.knockCheck, !k.heard {
                Text("Not heard — knock harder, near the microphone.").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.top, 4)
    }

    private func impulseRow(title: String, pending: Bool, result: ImpulseCheck.Result?, needFelt: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Button(action: action) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
                .buttonStyle(.bordered)
            Group {
                if pending { ProgressView().controlSize(.small) }
                else if let r = result {
                    HStack(spacing: 6) {
                        Text("heard " + (r.heard ? "✓" : "✗")).foregroundStyle(r.heard ? .green : .red)
                        if needFelt { Text("felt " + (r.felt == true ? "✓" : "✗")).foregroundStyle(r.felt == true ? .green : .red) }
                    }
                } else { Text("not yet").foregroundStyle(.secondary) }
            }
            .font(.caption.monospaced())
        }
    }

    // B3: stages and the drift bout carry their own RPE button with a countdown ring.
    private var rpeActions: some View {
        HStack(spacing: 12) {
            if let due = vm.rpeDueIn { rpeRing(due: due) }
            else { Label("RPE taken", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout) }
            Spacer()
            Button { vm.markRPE() } label: { Label("RPE taken", systemImage: "number").frame(minHeight: 36) }
                .buttonStyle(.borderedProminent)
        }
        .padding(.top, 4)
    }

    private func rpeRing(due: Double) -> some View {
        let window = 30.0
        let frac = due <= 0 ? 1 : max(0, 1 - due / window)
        return HStack(spacing: 8) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 5)
                Circle().trim(from: 0, to: frac).stroke(due <= 0 ? Color.orange : Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
            }
            .frame(width: 34, height: 34)
            Text(due <= 0 ? "RPE due now" : "RPE in " + Self.mmss(due)).font(.callout.monospaced()).foregroundStyle(due <= 0 ? .orange : .secondary)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) { content() }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.5), lineWidth: 1))
    }

    // MARK: Bottom bar (B1 thumb zone)

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if vm.isEnded {
                HoldButton(title: "Stop recording", tint: .red) { vm.stop() }
            } else {
                HoldButton(title: vm.nextTitle ?? "—", enabled: vm.nextTitle != nil) { vm.markNext() }
            }
            HStack(spacing: 8) {   // only "go on" lives down here: Undo, Note, More
                Button { vm.undo() } label: {
                    VStack(spacing: 0) {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                        if let l = vm.undoLabel { Text(Self.shortTitle(l)).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .disabled(vm.undoLabel == nil)
                .accessibilityLabel(vm.undoLabel.map { "Undo \(Self.shortTitle($0))" } ?? "Undo")
                barButton("Note", "square.and.pencil") { showNote = true }
                Menu {
                    Button("Speech now", systemImage: "waveform") { vm.markFree("speech") }
                    if vm.skipTargets.contains(where: { $0 != "session_end" }) {
                        Section("Skip to…") {
                            ForEach(vm.skipTargets.filter { $0 != "session_end" }, id: \.self) { l in
                                Button(Self.shortTitle(l)) { vm.skip(to: l) }
                            }
                        }
                    }
                    if !vm.isEnded {
                        Button("End session", systemImage: "flag.checkered") { vm.endSession() }
                    }
                    Divider()
                    Button("Abort session…", systemImage: "xmark.octagon", role: .destructive) { showAbort = true }
                } label: {
                    Label("More", systemImage: "ellipsis.circle").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("More: speech, skip to, end session, abort")
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
        .background(.bar)
    }

    private func barButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
    }

    static func shortTitle(_ label: String) -> String { ProtocolStep.info(for: label)?.title ?? label.replacingOccurrences(of: "_", with: " ") }
    static func mmss(_ s: Double) -> String { let t = max(0, Int(s.rounded())); return String(format: "%d:%02d", t / 60, t % 60) }
}
