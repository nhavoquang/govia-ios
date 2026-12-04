import SwiftUI
import UIKit

/// Interactive watch-face dial allowing the user to drag-rotate the Wrist Angle Offset (`wo` in [-60°, +60°]).
struct WristAnglePicker: View {
    @ObservedObject var settings: WatchSettings
    var onCommit: () -> Void

    @State private var lastSnap: Int = 0

    private var angleText: String {
        let v = settings.wristOffsetDeg
        return v > 0 ? "+\(v)°" : "\(v)°"
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                IconTile(symbol: "rotate.right.fill", color: Theme.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Bù góc đeo cổ tay", "Wrist angle offset"))
                    Text(L("Kéo mũi tên để xoay bản đồ theo góc nhìn tay lái",
                           "Drag the arrow to tilt the map to your wrist angle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(angleText)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(settings.wristOffsetDeg == 0 ? Color.secondary : Theme.teal)
            }

            GeometryReader { geo in
                let size = geo.size
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) * 0.42
                // Watch rotates road/arrow counter-clockwise for positive `wo` (+30° = left tilt).
                let visualDeg = Double(-settings.wristOffsetDeg)
                let rad = visualDeg * .pi / 180
                let handle = CGPoint(
                    x: center.x + CGFloat(sin(rad)) * radius,
                    y: center.y - CGFloat(cos(rad)) * radius
                )

                ZStack {
                    // Watch body mockup
                    RoundedRectangle(cornerRadius: settings.faceShape == .round ? size.width / 2 : 34, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.10, blue: 0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: settings.faceShape == .round ? size.width / 2 : 34, style: .continuous)
                                .stroke(Color.primary.opacity(0.2), lineWidth: 2)
                        )

                    // Reference arc [-60°, +60°]
                    Circle()
                        .trim(from: 0, to: 1.0 / 3.0)
                        .stroke(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-150))
                        .frame(width: radius * 2, height: radius * 2)

                    // 0° vertical reference tick
                    Path { p in
                        p.move(to: CGPoint(x: center.x, y: center.y - radius - 8))
                        p.addLine(to: CGPoint(x: center.x, y: center.y - radius + 6))
                    }
                    .stroke(Color.white.opacity(0.45), lineWidth: 2)

                    // Simulated road line matching exact watch rotation
                    Path { p in
                        p.move(to: CGPoint(x: center.x, y: center.y + radius * 0.65))
                        p.addLine(to: CGPoint(x: center.x, y: center.y - radius * 0.72))
                    }
                    .stroke(Theme.teal, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(visualDeg))

                    // Direction arrow at center
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 4)
                        .rotationEffect(.degrees(visualDeg))

                    // Draggable knob on arc
                    Circle()
                        .fill(Theme.teal)
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                        .shadow(radius: 4)
                        .position(handle)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let dx = value.location.x - center.x
                            let dy = center.y - value.location.y
                            let deg = Int((atan2(dx, dy) * 180 / .pi).rounded())
                            let clamped = max(-60, min(60, -deg))
                            if clamped != settings.wristOffsetDeg {
                                settings.wristOffsetDeg = clamped
                                if (clamped == 0 || clamped == 30 || clamped == -30) && lastSnap != clamped {
                                    lastSnap = clamped
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                            }
                        }
                        .onEnded { _ in
                            onCommit()
                        }
                )
            }
            .frame(width: 170, height: 196)

            HStack(spacing: 8) {
                presetButton(30, label: L("+30° (Trái)", "+30° (Left)"))
                presetButton(0, label: L("0° (Đặt lại)", "0° (Reset)"))
                presetButton(-30, label: L("-30° (Phải)", "-30° (Right)"))
            }
        }
        .padding(.vertical, 6)
    }

    private func presetButton(_ deg: Int, label: String) -> some View {
        let selected = settings.wristOffsetDeg == deg
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            settings.wristOffsetDeg = deg
            onCommit()
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(selected ? Theme.teal : Color.primary.opacity(0.08), in: Capsule())
                .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}
