import CoreLocation
import Foundation

/// In-place route simulator for testing live `pos`, `vp`, `lbl`, `sl/nsl`, and off-route on Watch Fit 4 at a desk.
@MainActor
final class RouteSimulator: ObservableObject {
    @Published var isActive = false
    @Published var isPlaying = false
    @Published var speedKmh: Double = 40
    @Published var simDist: Double = 0
    @Published var offRouteActive = false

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
        offRouteActive = true
        offRouteUntil = Date().addingTimeInterval(seconds)
        emitCurrent()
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
