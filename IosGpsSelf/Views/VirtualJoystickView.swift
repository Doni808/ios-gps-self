import SwiftUI

struct VirtualJoystickView: View {
    let enabled: Bool
    let size: CGFloat
    let onMove: (Double, Double) -> Void
    let onRelease: () -> Void

    @State private var knobOffset: CGSize = .zero

    private var maxRadius: CGFloat { size * 0.34 }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(.secondarySystemBackground).opacity(0.9))
                .overlay(
                    Circle()
                        .strokeBorder(enabled ? Color.cyan.opacity(0.6) : Color.gray.opacity(0.35), lineWidth: 2)
                )

            // Crosshair
            Path { path in
                let half = size / 2
                path.move(to: CGPoint(x: half, y: 14))
                path.addLine(to: CGPoint(x: half, y: size - 14))
                path.move(to: CGPoint(x: 14, y: half))
                path.addLine(to: CGPoint(x: size - 14, y: half))
            }
            .stroke(Color.gray.opacity(0.28), lineWidth: 1)

            // Cardinal letters
            VStack {
                Text("С").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("Ю").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)

            HStack {
                Text("З").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("В").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)

            // Draggable knob
            Circle()
                .fill(enabled ? Color.cyan : Color.gray)
                .frame(width: size * 0.34, height: size * 0.34)
                .shadow(color: (enabled ? Color.cyan : Color.black).opacity(0.4), radius: 8)
                .offset(knobOffset)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard enabled else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let dist = hypot(dx, dy)
                    let clampedDist = min(dist, maxRadius)
                    let scale = dist > 0.001 ? clampedDist / dist : 0
                    let cx = dx * scale
                    let cy = dy * scale
                    knobOffset = CGSize(width: cx, height: cy)
                    onMove(Double(cx / maxRadius), Double(cy / maxRadius))
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                        knobOffset = .zero
                    }
                    onRelease()
                }
        )
        .opacity(enabled ? 1.0 : 0.5)
    }
}
