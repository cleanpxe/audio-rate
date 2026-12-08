import SwiftUI
import UIKit

/// Fix 1: an action that needs a 0.6 s press. The fill shows progress; a haptic confirms. A stray tap does nothing.
struct HoldButton: View {
    let title: String
    var tint: Color = .accentColor
    var height: CGFloat = 56
    var enabled = true
    let action: () -> Void
    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(tint.opacity(enabled ? 0.35 : 0.15))
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 14).fill(tint).frame(width: g.size.width * progress)
            }
            HStack(spacing: 6) {
                Image(systemName: "hand.point.up.left.fill")
                Text("Hold ▸ \(title)").fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .opacity(enabled ? 1 : 0.5)
        .onLongPressGesture(minimumDuration: 0.6, pressing: { pressing in
            guard enabled else { return }
            withAnimation(pressing ? .linear(duration: 0.6) : .easeOut(duration: 0.15)) { progress = pressing ? 1 : 0 }
        }, perform: {
            guard enabled else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            progress = 0
            action()
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold to \(title)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if enabled { action() } }
    }
}
