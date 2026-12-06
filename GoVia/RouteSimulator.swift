import CoreLocation
import Foundation
import SwiftUI

/// In-place route simulator for testing live `pos`, `vp`, `lbl`, `sl/nsl`, and off-route on Watch Fit 4 at a desk.
@MainActor
final class RouteSimulator: ObservableObject {
    @Published var isActive = false
    @Published var isPlaying = false
    @Published var speedKmh: Double = 40
    @Published var simDist: Double = 0
    @Published var offRouteActive = false

    var totalDist: Double { cumDist.last ?? 0 }

    private var coords: [CLLocationCoordinate2D] = []
    private var cumDist: [Double] = []
    private var turnDistances: [Double] = []
    private var task: Task<Void, Never>?
    private var offRouteUntil: Date?
    var onLocation: ((CLLocation) -> Void)?

    func configure(route: RouteResult?) {
        stop()
        guard let route, route.coordinates.count >= 2 else {
            coords = []
            cumDist = []
            turnDistances = []
            return
        }
        coords = route.coordinates
        cumDist = [0]
        for i in 1..<coords.count {
            let a = CLLocation(latitude: coords[i - 1].latitude, longitude: coords[i - 1].longitude)
            let b = CLLocation(latitude: coords[i].latitude, longitude: coords[i].longitude)
            cumDist.append(cumDist[i - 1] + a.distance(from: b))
        }
        var accDist = 0.0
        turnDistances = route.turns.map {
            accDist += $0.distance
            return accDist
        }
        simDist = 0
    }

    func play() {
        guard !coords.isEmpty else { return }
        isActive = true
        isPlaying = true
        startLoop()
    }

    func pause() {
        isPlaying = false
        task?.cancel()
        task = nil
    }

    func reset() {
        simDist = 0
        offRouteActive = false
        offRouteUntil = nil
        emitCurrent()
    }

    func jumpBeforeNextTurn() {
        if let next = turnDistances.first(where: { $0 > simDist + 110 }) {
            simDist = max(0, next - 100)
            emitCurrent()
        }
    }

    func triggerOffRoute(seconds: TimeInterval = 5.0) {
        if !isActive { isActive = true }
        offRouteActive = true
        offRouteUntil = Date().addingTimeInterval(seconds)
        emitCurrent()
    }

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    func stop() {
        isActive = false
        isPlaying = false
        offRouteActive = false
        offRouteUntil = nil
        task?.cancel()
        task = nil
    }

    private func startLoop() {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, self.isPlaying else { return }
                let total = self.cumDist.last ?? 0
                if self.simDist < total {
                    self.simDist = min(total, self.simDist + (self.speedKmh / 3.6) * 0.5)
                }
                if let until = self.offRouteUntil, Date() >= until {
                    self.offRouteActive = false
                    self.offRouteUntil = nil
                }
                self.emitCurrent()
            }
        }
    }

    private func emitCurrent() {
        guard coords.count >= 2, let total = cumDist.last, total > 0 else { return }
        let d = min(total, max(0, simDist))
        var seg = 0
        while seg < cumDist.count - 2 && cumDist[seg + 1] < d { seg += 1 }
        let segLen = max(0.1, cumDist[seg + 1] - cumDist[seg])
        let f = (d - cumDist[seg]) / segLen
        var lat = coords[seg].latitude + (coords[seg + 1].latitude - coords[seg].latitude) * f
        var lon = coords[seg].longitude + (coords[seg + 1].longitude - coords[seg].longitude) * f

        let dLat = (coords[seg + 1].latitude - coords[seg].latitude) * 110_540
        let dLon = (coords[seg + 1].longitude - coords[seg].longitude) * cos(lat * .pi / 180) * 111_320
        var course = atan2(dLon, dLat) * 180 / .pi
        if course < 0 { course += 360 }

        if offRouteActive {
            let perpRad = (course + 90) * .pi / 180
            lat += cos(perpRad) * 55 / 110_540
            lon += sin(perpRad) * 55 / (cos(lat * .pi / 180) * 111_320)
        }

        let loc = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
            altitude: 5,
            horizontalAccuracy: 8,
            verticalAccuracy: 10,
            course: course,
            speed: speedKmh / 3.6,
            timestamp: Date()
        )
        onLocation?(loc)
    }
}

/// Collapsible left-edge drawer for "Route Simulator (Test)" so it never covers the bottom bar.
struct RouteSimulatorPanel: View {
    @ObservedObject var sim: RouteSimulator
    @State private var expanded = false
    private let presets: [Double] = [0, 20, 40, 60, 80]

    var body: some View {
        HStack(spacing: 0) {
            if expanded {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                expanded = false
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.primary)
                                .frame(width: 26, height: 26)
                                .background(Color.primary.opacity(0.1), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("Thu gọn giả lập", "Collapse simulator"))

                        Image(systemName: "play.circle.fill")
                            .foregroundStyle(sim.isPlaying ? .green : .purple)
                        Text(L("Giả lập", "Test"))
                            .font(.caption.weight(.bold))
                        Text("\(Int(sim.simDist))/\(Int(sim.totalDist))m")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if sim.offRouteActive {
                            Text("OFF")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.25), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 4)
                        Button {
                            sim.togglePlay()
                        } label: {
                            Image(systemName: sim.isPlaying ? "pause.fill" : "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 28, height: 28)
                                .background(Theme.teal.opacity(0.2), in: Circle())
                        }
                        Button {
                            sim.reset()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.1), in: Circle())
                        }
                        Button {
                            sim.jumpBeforeNextTurn()
                        } label: {
                            Text("-100m")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(Color.blue.opacity(0.2), in: Capsule())
                        }
                        Button {
                            sim.triggerOffRoute()
                        } label: {
                            Text(L("Lệch", "Off"))
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(Color.orange.opacity(0.22), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }

                    HStack(spacing: 6) {
                        ForEach(presets, id: \.self) { kmh in
                            let active = Int(sim.speedKmh) == Int(kmh)
                            Button {
                                sim.speedKmh = kmh
                            } label: {
                                Text("\(Int(kmh))")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(active ? Theme.teal : Color.primary.opacity(0.08), in: Capsule())
                                    .foregroundStyle(active ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                        Text("km/h")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.14)))
                .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                .padding(.horizontal, 12)
                .transition(.move(edge: .leading).combined(with: .opacity))
            } else {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                        expanded = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: sim.isPlaying ? "play.circle.fill" : "wrench.and.screwdriver.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(sim.isPlaying ? .green : Theme.teal)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                    .padding(.leading, 8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Mở bảng giả lập", "Expand simulator"))
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: expanded)
    }
}
