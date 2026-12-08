import SwiftUI

struct LiveGraphsView: View {
    @ObservedObject var model: LiveGraphsModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact { HStack {
                Text("ECG · last 20 s").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let r = model.ecgRangeUv {
                    Text("\(Int(r.lo))…\(Int(r.hi)) µV").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            } }
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.black)
                if model.ecgPoints.count > 1 {
                    Canvas { ctx, size in
                        for s in stride(from: 5.0, to: 20.0, by: 5.0) {         // a line every 5 s
                            let x = size.width * (1 - s / 20)
                            ctx.stroke(Path { p in p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)) },
                                       with: .color(.white.opacity(0.12)), lineWidth: 1)
                        }
                        var path = Path()
                        for (i, pt) in model.ecgPoints.enumerated() {
                            let p = CGPoint(x: pt.x * size.width, y: (1 - pt.y) * (size.height - 8) + 4)
                            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                        ctx.stroke(path, with: .color(.green), lineWidth: 1.2)
                    }
                } else {
                    Text("no strap recording").font(.caption).foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(height: compact ? 34 : 90)

            AudioSpectrogramView(image: model.spectrogram, maxHz: model.maxHz, compact: compact)
        }
        .padding(.vertical, 4)
    }
}

struct AudioSpectrogramView: View {
    let image: CGImage?
    let maxHz: Double
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact {
                Text("Spectrogram · 0–\(maxHz / 1000, specifier: "%.1f") kHz")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ZStack {
                if let image {
                    Image(decorative: image, scale: 1).interpolation(.none).resizable()
                } else {
                    Color.black
                }
                if !compact {
                    GeometryReader { geometry in
                        ForEach([1, 2, 3].filter { Double($0) * 1000 < maxHz }, id: \.self) { k in
                            Text("\(k) kHz").font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.85))
                                .position(x: 22, y: geometry.size.height * (1 - Double(k) * 1000 / maxHz))
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .frame(height: compact ? 40 : 120)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            if !compact {
                HStack {
                    Text("−\(Int(LiveFeed.windowSeconds)) s"); Spacer(); Text("now")
                }
                .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Audio spectrogram, last \(Int(LiveFeed.windowSeconds)) seconds")
    }
}
