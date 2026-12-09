import SwiftUI
import UIKit

/// Interactive HUD layout editor for the watch screen:
/// - Left corridor (`x` in `0..32%`): drag `trip` (4-stat box), `sl` (speed limit), and spare slots `ext1`, `ext2`.
/// - Right corridor (`x >= 66%`): drag `clk` (current time pill) when enabled.
/// - Preserves a clear center corridor for the arrow & route and offers "Đặt lại mặc định" for both face shapes.
struct HudLayoutPicker: View {
    enum Slot: String, CaseIterable, Identifiable {
        case trip, sl, ext1, ext2, clk
        var id: String { rawValue }
        var label: String {
            switch self {
            case .trip: return L("4 thông số", "Trip box")
            case .sl: return L("Tốc độ", "Speed")
            case .ext1: return L("Camera", "Camera")
            case .ext2: return L("Đèn đỏ", "Traffic light")
            case .clk: return L("Giờ", "Clock")
            }
        }
    }

    @ObservedObject var settings: WatchSettings
    var onCommit: () -> Void

    @State private var selected: Slot = .trip
    @State private var showSparePreview = false

    private var shape: WatchSettings.FaceShape { settings.faceShape }
    private var aspect: CGFloat {
        let s = ClockZone.screen(shape)
        return s.width / s.height
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                IconTile(symbol: "rectangle.3.group.fill", color: Theme.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Bố cục HUD trên đồng hồ", "Watch HUD layout"))
                    Text(L("Chạm chọn ô rồi kéo trong hành lang trái / phải", "Tap a widget and drag within left / right corridor"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Picker(L("Mặt đồng hồ", "Watch face"), selection: $settings.faceShape) {
                ForEach(WatchSettings.FaceShape.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: settings.faceShape) { _ in onCommit() }

            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    watchCanvas(size)
                    // Left corridor highlight (0..32%)
                    Rectangle()
                        .fill(Theme.teal.opacity(0.08))
                        .overlay(
                            Rectangle()
                                .strokeBorder(Theme.teal.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        )
                        .frame(width: size.width * 0.32, height: size.height * 0.72)
                        .position(x: size.width * 0.16, y: size.height * 0.38)
                        .clipShape(outline(size))
                    // Right corridor highlight (>= 66%) for clock, camera & traffic light
                    Rectangle()
                        .fill(Color.white.opacity(0.06))
                        .overlay(
                            Rectangle()
                                .strokeBorder(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        )
                        .frame(width: size.width * 0.34, height: size.height * 0.72)
                        .position(x: size.width * 0.83, y: size.height * 0.38)
                        .clipShape(outline(size))

                    draggableWidget(.trip, size: size, label: "42 km/h\n3,2 km\n6 phút", w: 0.22, h: 0.24, tint: Color(white: 0.16))
                    draggableWidget(.sl, size: size, label: "50", w: 0.14, h: 0.12, tint: .white, textColor: .black, border: .red, isCircle: true)
                        .opacity(settings.showSpeedLimit ? 1 : 0.45)
                    draggableWidget(.ext1, size: size, label: "CAM", w: 0.14, h: 0.12, tint: .red, border: .white, isCircle: true)
                        .opacity(settings.showAlerts ? 1 : 0.45)
                    draggableWidget(.ext2, size: size, label: "🚦", w: 0.12, h: 0.15, tint: Color(white: 0.14), border: Color.white.opacity(0.4))
                        .opacity(settings.showAlerts ? 1 : 0.45)
                    if settings.showClock {
                        draggableWidget(.clk, size: size, label: "09:41", w: 0.19, h: 0.07, tint: Color(white: 0.18))
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .aspectRatio(aspect, contentMode: .fit)
            .frame(maxWidth: shape == .rectangle ? 210 : 230)
            .animation(.easeInOut(duration: 0.2), value: shape)

            HStack {
                Text(L("Đang chọn: \(selected.label)", "Selected: \(selected.label)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("Đặt lại mặc định", "Reset defaults")) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    settings.resetHudDefaults()
                    onCommit()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 6)
    }

    private func point(for slot: Slot) -> CGPoint {
        switch (slot, shape) {
        case (.trip, .rectangle): return settings.hudTripRect
        case (.sl, .rectangle): return settings.hudSlRect
        case (.ext1, .rectangle): return settings.hudExt1Rect
        case (.ext2, .rectangle): return settings.hudExt2Rect
        case (.clk, .rectangle): return settings.clockRect
        case (.trip, .round): return settings.hudTripRound
        case (.sl, .round): return settings.hudSlRound
        case (.ext1, .round): return settings.hudExt1Round
        case (.ext2, .round): return settings.hudExt2Round
        case (.clk, .round): return settings.clockRound
        }
    }

    private func setPoint(_ p: CGPoint, for slot: Slot) {
        switch (slot, shape) {
        case (.trip, .rectangle): settings.hudTripRect = p
        case (.sl, .rectangle): settings.hudSlRect = p
        case (.ext1, .rectangle): settings.hudExt1Rect = p
        case (.ext2, .rectangle): settings.hudExt2Rect = p
        case (.clk, .rectangle): settings.clockRect = p
        case (.trip, .round): settings.hudTripRound = p
        case (.sl, .round): settings.hudSlRound = p
        case (.ext1, .round): settings.hudExt1Round = p
        case (.ext2, .round): settings.hudExt2Round = p
        case (.clk, .round): settings.clockRound = p
        }
    }

    private func clamp(_ raw: CGPoint, for slot: Slot) -> CGPoint {
        if slot == .clk {
            return ClockZone.clamp(raw, shape: shape)
        }
        let minY: CGFloat = shape == .round ? 0.18 : 0.12
        let maxY: CGFloat = slot == .sl ? 0.77 : 0.68
        let y = min(max(raw.y, minY), maxY)
        if slot == .ext1 || slot == .ext2 {
            // Allow dragging Camera / Traffic Light in either left or right corridor
            if raw.x >= 0.5 {
                let rMin: CGFloat = 0.74
                let rMax: CGFloat = shape == .round ? 0.84 : 0.88
                return CGPoint(x: min(max(raw.x, rMin), rMax), y: y)
            }
        }
        let minX: CGFloat = shape == .round ? 0.16 : 0.12
        let maxX: CGFloat = 0.26
        return CGPoint(x: min(max(raw.x, minX), maxX), y: y)
    }

    private func draggableWidget(_ slot: Slot, size: CGSize, label: String, w: CGFloat, h: CGFloat,
                                 tint: Color, textColor: Color = .white, border: Color? = nil, isCircle: Bool = false) -> some View {
        let p = point(for: slot)
        let active = selected == slot
        return Text(label)
            .font(.system(size: isCircle ? 11 : 9, weight: .bold))
            .multilineTextAlignment(.center)
            .foregroundStyle(textColor)
            .frame(width: size.width * w, height: size.height * h)
            .background(tint, in: RoundedRectangle(cornerRadius: isCircle ? 99 : 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: isCircle ? 99 : 8, style: .continuous)
                    .stroke(active ? Theme.teal : (border ?? Color.white.opacity(0.25)), lineWidth: active ? 2.5 : (border != nil ? 2 : 1))
            )
            .position(x: p.x * size.width, y: p.y * size.height)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        selected = slot
                        let norm = CGPoint(x: value.location.x / max(1, size.width),
                                           y: value.location.y / max(1, size.height))
                        setPoint(clamp(norm, for: slot), for: slot)
                    }
                    .onEnded { _ in onCommit() }
            )
    }

    private func outline(_ size: CGSize) -> AnyShape {
        shape == .rectangle
            ? AnyShape(RoundedRectangle(cornerRadius: size.width * 0.18, style: .continuous))
            : AnyShape(Circle())
    }

    private func watchCanvas(_ size: CGSize) -> some View {
        let face = outline(size)
        return ZStack {
            face.fill(Color(white: 0.08))
            Path { p in
                p.move(to: CGPoint(x: size.width * 0.52, y: size.height * 0.72))
                p.addLine(to: CGPoint(x: size.width * 0.52, y: size.height * 0.40))
                p.addLine(to: CGPoint(x: size.width * 0.42, y: size.height * 0.24))
            }
            .stroke(Theme.teal.opacity(0.6), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            Image(systemName: "location.north.fill")
                .font(.system(size: size.width * 0.08))
                .foregroundStyle(.white)
                .position(x: size.width * 0.52, y: size.height * 0.60)
            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(height: size.height * 0.22)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .clipShape(face)
        .overlay(face.stroke(Color(white: 0.35), lineWidth: 3.5))
    }
}
