import SwiftUI
import UIKit

/// Where the watch's time pill may sit: the right-hand strip of the screen, kept fully inside the
/// visible face (rounded corners on the Fit, the circle on round watches). Pure geometry, unit tested.
enum ClockZone {
    /// Screen size in watch pixels used for the geometry (Fit 4 is 408 × 480; round faces are square).
    static func screen(_ shape: WatchSettings.FaceShape) -> CGSize {
        shape == .rectangle ? CGSize(width: 408, height: 480) : CGSize(width: 466, height: 466)
    }
    /// The watch draws the time in a 76 × 30 px pill.
    static let pill = CGSize(width: 76, height: 30)
    /// Gap kept between the pill and the screen edge.
    static let margin: CGFloat = 6
    /// The strip starts at this fraction of the width (the area the user marked).
    static let stripStart: CGFloat = 0.66

    static func defaultPoint(_ shape: WatchSettings.FaceShape) -> CGPoint {
        shape == .rectangle ? CGPoint(x: 0.78, y: 0.056) : CGPoint(x: 0.70, y: 0.20)
    }

    /// The strip, as fractions of the screen, that the pill may cover.
    static func strip(_ shape: WatchSettings.FaceShape) -> CGRect {
        CGRect(x: stripStart, y: 0, width: 1 - stripStart, height: 1)
    }

    /// Moves a wanted centre (fractions of the screen) to the nearest place where the whole pill is
    /// inside the strip and the face. Keeps the height the finger chose whenever it can.
    static func clamp(_ wanted: CGPoint, shape: WatchSettings.FaceShape) -> CGPoint {
        let size = screen(shape)
        let hw = pill.width / 2, hh = pill.height / 2
        let minX = stripStart * size.width + hw, maxX = size.width - margin - hw
        let minY = margin + hh, maxY = size.height - margin - hh
        var x = min(max(wanted.x * size.width, minX), maxX)
        var y = min(max(wanted.y * size.height, minY), maxY)

        if !fits(CGPoint(x: x, y: y), shape: shape) {
            // Slide left inside the strip first (keeps the chosen height)…
            var found = false
            var tx = x
            while tx > minX {
                tx -= 1
                if fits(CGPoint(x: tx, y: y), shape: shape) { x = tx; found = true; break }
            }
            // …else move towards the vertical middle until it fits.
            if !found {
                x = minX
                let mid = size.height / 2
                while !fits(CGPoint(x: x, y: y), shape: shape) && abs(y - mid) > 1 {
                    y += y < mid ? 1 : -1
                }
            }
        }
        return CGPoint(x: x / size.width, y: y / size.height)
    }

    /// True when every corner of the pill centred at `c` (watch pixels) is inside the face.
    static func fits(_ c: CGPoint, shape: WatchSettings.FaceShape) -> Bool {
        let size = screen(shape)
        let hw = pill.width / 2, hh = pill.height / 2
        let corners = [CGPoint(x: c.x - hw, y: c.y - hh), CGPoint(x: c.x + hw, y: c.y - hh),
                       CGPoint(x: c.x - hw, y: c.y + hh), CGPoint(x: c.x + hw, y: c.y + hh)]
        switch shape {
        case .round:
            let r = size.width / 2 - margin
            return corners.allSatisfy { hypot($0.x - size.width / 2, $0.y - size.height / 2) <= r }
        case .rectangle:
            let r = size.width * 0.18   // corner radius of the Fit screen
            return corners.allSatisfy { p in
                guard p.x >= margin, p.x <= size.width - margin, p.y >= margin, p.y <= size.height - margin else { return false }
                // Inside a rounded corner region: check the distance to that corner's arc centre.
                let cx = p.x < r ? r : (p.x > size.width - r ? size.width - r : p.x)
                let cy = p.y < r ? r : (p.y > size.height - r ? size.height - r : p.y)
                return hypot(p.x - cx, p.y - cy) <= r - margin
            }
        }
    }
}

/// Draws the watch's navigation screen; the time pill can be dragged anywhere in the right-hand strip.
/// Each face shape keeps its own position; both are sent to the watch, which uses its own.
struct ClockPositionPicker: View {
    @ObservedObject var settings: WatchSettings
    /// Position while the finger is down; saved when it lifts, so the watch gets one clean value.
    @State private var dragging: CGPoint?

    private var shape: WatchSettings.FaceShape { settings.faceShape }
    private var saved: CGPoint { shape == .rectangle ? settings.clockRect : settings.clockRound }
    private var aspect: CGFloat {
        let s = ClockZone.screen(shape)
        return s.width / s.height
    }

    var body: some View {
        VStack(spacing: 14) {
            Picker(L("Mặt đồng hồ", "Watch face"), selection: $settings.faceShape) {
                ForEach(WatchSettings.FaceShape.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    screen(size)
                    strip(size)
                    pill(size)
                }
                .frame(width: size.width, height: size.height)
                .coordinateSpace(name: "face")
            }
            .aspectRatio(aspect, contentMode: .fit)
            .frame(maxWidth: shape == .rectangle ? 200 : 230)
            .animation(.easeInOut(duration: 0.2), value: shape)

            HStack {
                Text(L("Kéo ô giờ trong vùng bên phải", "Drag the time within the right-hand area"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("Đặt lại", "Reset")) {
                    set(ClockZone.defaultPoint(shape))
                }
                .font(.footnote)
                .disabled(saved == ClockZone.defaultPoint(shape))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private func set(_ point: CGPoint) {
        if shape == .rectangle { settings.clockRect = point } else { settings.clockRound = point }
    }

    // MARK: Drawing

    private func outline(_ size: CGSize) -> AnyShape {
        shape == .rectangle
            ? AnyShape(RoundedRectangle(cornerRadius: size.width * 0.18, style: .continuous))
            : AnyShape(Circle())
    }

    private func screen(_ size: CGSize) -> some View {
        let face = outline(size)
        return ZStack {
            face.fill(Color(white: 0.08))
            // A hint of the route and the bottom panel, so the layout reads as the nav screen.
            Path { p in
                p.move(to: CGPoint(x: size.width * 0.45, y: size.height * 0.72))
                p.addLine(to: CGPoint(x: size.width * 0.45, y: size.height * 0.42))
                p.addLine(to: CGPoint(x: size.width * 0.33, y: size.height * 0.28))
            }
            .stroke(Theme.teal.opacity(0.55), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            Image(systemName: "location.north.fill")
                .font(.system(size: size.width * 0.08))
                .foregroundStyle(.white)
                .position(x: size.width * 0.45, y: size.height * 0.64)
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: size.height * 0.25)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .clipShape(face)
        .overlay(face.stroke(Color(white: 0.35), lineWidth: 4))
    }

    /// The area the pill may move in, as a faint dashed outline (clipped to the face).
    private func strip(_ size: CGSize) -> some View {
        let r = ClockZone.strip(shape)
        return Rectangle()
            .fill(Color.white.opacity(dragging == nil ? 0.03 : 0.07))
            .overlay(Rectangle().strokeBorder(Color.white.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            .frame(width: size.width * r.width, height: size.height * r.height)
            .position(x: size.width * r.midX, y: size.height * r.midY)
            .clipShape(outline(size))
            .allowsHitTesting(false)
    }

    private func pill(_ size: CGSize) -> some View {
        let point = dragging ?? saved
        let screen = ClockZone.screen(shape)
        let width = size.width * ClockZone.pill.width / screen.width
        let height = size.height * ClockZone.pill.height / screen.height
        return Text(Self.sampleTime)
            .font(.system(size: max(9, height * 0.62), weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(width: width, height: height)
            .background(RoundedRectangle(cornerRadius: height / 2.5, style: .continuous).fill(Color(red: 0.11, green: 0.12, blue: 0.13)))
            .overlay(RoundedRectangle(cornerRadius: height / 2.5, style: .continuous).strokeBorder(Theme.teal, lineWidth: 2))
            .scaleEffect(dragging == nil ? 1 : 1.12)
            .shadow(color: .black.opacity(dragging == nil ? 0 : 0.4), radius: 6)
            .position(x: size.width * point.x, y: size.height * point.y)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("face"))
                    .onChanged { value in
                        let wanted = CGPoint(x: value.location.x / size.width, y: value.location.y / size.height)
                        dragging = ClockZone.clamp(wanted, shape: shape)
                    }
                    .onEnded { _ in
                        if let dragging { set(dragging) }
                        dragging = nil
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
            )
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: dragging == nil)
            .accessibilityLabel(L("Vị trí giờ", "Clock position"))
    }

    private static var sampleTime: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: Date())
    }
}
