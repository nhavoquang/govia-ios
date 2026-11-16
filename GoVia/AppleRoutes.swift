import CoreLocation
import MapKit

/// Extra route choices from Apple Maps.
///
/// Apple Maps often picks a different (and, with live traffic, better) way than OSRM. Its path is
/// only used as a suggestion: GoVia asks OSRM for a route through a few points of that path, so the
/// line on the map, the turns and the street names still come from OpenStreetMap, which is what the
/// watch draws. A suggestion that OSRM cannot follow closely is dropped.
enum AppleRoutePlanner {
    /// Apple's driving routes (with its alternatives), as coordinate lines. Empty on any error,
    /// for example where Apple has no directions.
    static func paths(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) async -> [[CLLocationCoordinate2D]] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = .automobile
        request.requestsAlternateRoutes = true
        guard let response = try? await MKDirections(request: request).calculate() else { return [] }
        return response.routes.map { route in
            let n = route.polyline.pointCount
            var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: n)
            route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: n))
            return coords
        }
    }

    /// Points along `line` for OSRM to pass through, each with the direction of travel there.
    /// About one every 1.2 km (1 to 6), kept away from bends so a via point never sits on a turn.
    static func viaPoints(_ line: [CLLocationCoordinate2D]) -> [(CLLocationCoordinate2D, Double)] {
        let measure = Measure(line)
        let total = measure.length
        guard total > 400 else { return [] }
        let count = min(6, max(1, Int(total / 1200)))
        var result: [(CLLocationCoordinate2D, Double)] = []
        for i in 1...count {
            var d = total * Double(i) / Double(count + 1)
            // Slide forward (up to 300 m) until the road is straight for 40 m on both sides.
            var tries = 0
            while tries < 10 && d + 70 < total && !measure.isStraight(around: d) {
                d += 30
                tries += 1
            }
            result.append((measure.point(at: d), measure.bearing(from: d - 15, to: d + 15)))
        }
        return result
    }

    /// Share of `a` (sampled every 40 m) that lies within `tolerance` metres of `b`.
    static func overlap(_ a: [CLLocationCoordinate2D], _ b: [CLLocationCoordinate2D], tolerance: Double = 25) -> Double {
        guard a.count >= 2, b.count >= 2 else { return 0 }
        let ma = Measure(a)
        let origin = a[0]
        let bx = b.map { project($0, origin: origin) }
        let samples = max(2, Int(ma.length / 40))
        var inside = 0
        for k in 0...samples {
            let p = project(ma.point(at: ma.length * Double(k) / Double(samples)), origin: origin)
            var best = Double.infinity
            for j in 1..<bx.count {
                best = min(best, segmentDistance(p, bx[j - 1], bx[j]))
                if best <= tolerance { break }
            }
            if best <= tolerance { inside += 1 }
        }
        return Double(inside) / Double(samples + 1)
    }

    /// Two routes are the same choice when each runs along the other almost all the way.
    static func isSame(_ a: [CLLocationCoordinate2D], _ b: [CLLocationCoordinate2D]) -> Bool {
        overlap(a, b) >= 0.9 && overlap(b, a) >= 0.9
    }

    /// OSRM's route through the via points really follows Apple's path (not a detour from a badly
    /// snapped point).
    static func follows(_ route: RouteResult, path: [CLLocationCoordinate2D]) -> Bool {
        let pathLength = Measure(path).length
        return route.distance <= pathLength * 1.15 + 300 && overlap(route.coordinates, path, tolerance: 40) >= 0.85
    }

    /// Adds Apple-based routes to the list. OSRM's fastest stays first; an Apple route takes a free
    /// place, else replaces OSRM's last alternative (unless the rider has picked that one).
    static func merge(_ current: [RouteResult], adding extra: [RouteResult], selectedId: UUID?, limit: Int = 3) -> [RouteResult] {
        var list = current
        for route in extra {
            if list.contains(where: { isSame($0.coordinates, route.coordinates) }) { continue }
            if list.count < limit {
                list.append(route)
            } else if let k = list.indices.last(where: { $0 > 0 && list[$0].source == .osm && list[$0].id != selectedId }) {
                list[k] = route
            }
        }
        return list
    }

    // MARK: Geometry (flat projection; fine for a city-size trip)

    private static func project(_ c: CLLocationCoordinate2D, origin: CLLocationCoordinate2D) -> CGPoint {
        let mPerDeg = 111_320.0
        return CGPoint(x: (c.longitude - origin.longitude) * mPerDeg * cos(origin.latitude * .pi / 180),
                       y: (c.latitude - origin.latitude) * mPerDeg)
    }

    private static func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        let t = len2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func angleDifference(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }

    /// Distances along a line.
    struct Measure {
        let points: [CLLocationCoordinate2D]
        let cumulative: [Double]
        var length: Double { cumulative.last ?? 0 }

        init(_ points: [CLLocationCoordinate2D]) {
            self.points = points
            var sums = [0.0]
            for i in points.indices.dropFirst() {
                let a = CLLocation(latitude: points[i - 1].latitude, longitude: points[i - 1].longitude)
                let b = CLLocation(latitude: points[i].latitude, longitude: points[i].longitude)
                sums.append(sums[i - 1] + a.distance(from: b))
            }
            cumulative = sums
        }

        func point(at distance: Double) -> CLLocationCoordinate2D {
            guard points.count >= 2 else { return points.first ?? kCLLocationCoordinate2DInvalid }
            let d = max(0, min(length, distance))
            var i = 1
            while i < cumulative.count - 1 && cumulative[i] < d { i += 1 }
            let span = cumulative[i] - cumulative[i - 1]
            let t = span > 0 ? (d - cumulative[i - 1]) / span : 0
            let a = points[i - 1], b = points[i]
            return CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                          longitude: a.longitude + (b.longitude - a.longitude) * t)
        }

        /// The four 20 m pieces from `d` − 40 to `d` + 40 all head the same way (within 20°).
        func isStraight(around d: Double) -> Bool {
            let pieces = [-40.0, -20, 0, 20].map { bearing(from: d + $0, to: d + $0 + 20) }
            return pieces.allSatisfy { AppleRoutePlanner.angleDifference($0, pieces[0]) < 20 }
        }

        /// Compass bearing (degrees) from the point at `d1` to the point at `d2`.
        func bearing(from d1: Double, to d2: Double) -> Double {
            let a = point(at: d1), b = point(at: d2)
            let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
            let dLon = (b.longitude - a.longitude) * .pi / 180
            let y = sin(dLon) * cos(lat2)
            let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
            let deg = atan2(y, x) * 180 / .pi
            return (deg + 360).truncatingRemainder(dividingBy: 360)
        }
    }
}
