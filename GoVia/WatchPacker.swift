import CoreLocation
import Foundation

/// The route as the watch draws it: integer metres relative to `origin`, x east, y north.
struct WatchRoute {
    struct Turn {
        var direction: String
        var distance: Int
        var street: String
        var at: Int          // index into `route`
    }

    struct Road {
        var major: Bool
        var points: [[Int]]
    }

    var origin: CLLocationCoordinate2D
    var totalMeters: Int
    var durationSeconds: Int
    var route: [[Int]]
    var turns: [Turn]
    var roads: [Road]
    var destinationName = ""
    /// Travel mode for the watch ETA: "foot", "bike" or "car".
    var mode = "foot"
}

/// Converts a route into the watch format and splits it into small JSON messages.
/// Wear Engine on iOS only sends short messages (about 1 KB), so every message stays under `maxMessageBytes`.
enum WatchPacker {
    static let maxMessageBytes = 900
    static let formatVersion = 1
    /// Budget for road coordinates sent to the watch (the lite JS heap is small).
    static let maxRoadPoints = 2500

    // MARK: Projection

    static func project(_ c: CLLocationCoordinate2D, origin: CLLocationCoordinate2D) -> (Double, Double) {
        let x = (c.longitude - origin.longitude) * cos(origin.latitude * .pi / 180) * 111_320
        let y = (c.latitude - origin.latitude) * 110_540
        return (x, y)
    }

    // MARK: Building

    static func build(route: RouteResult, roads: [RoadLine]) -> WatchRoute? {
        guard let origin = route.coordinates.first else { return nil }
        let projected = route.coordinates.map { project($0, origin: origin) }
        let keep = simplifyIndices(projected, tolerance: 4)
        let simple = keep.map { projected[$0] }
        let routeInts = simple.map { [Int($0.0.rounded()), Int($0.1.rounded())] }

        // Attach each turn to the nearest simplified vertex, never going backwards.
        var turns: [WatchRoute.Turn] = []
        var searchFrom = 0
        for turn in route.turns {
            let p = project(turn.location, origin: origin)
            var best = searchFrom
            var bestD = Double.greatestFiniteMagnitude
            for i in searchFrom..<simple.count {
                let dx = simple[i].0 - p.0
                let dy = simple[i].1 - p.1
                let d = dx * dx + dy * dy
                if d < bestD {
                    bestD = d
                    best = i
                }
            }
            searchFrom = best
            turns.append(WatchRoute.Turn(direction: turn.direction,
                                         distance: Int(turn.distance.rounded()),
                                         street: turn.street,
                                         at: best))
        }
        if let last = turns.last, last.direction == "arrive" {
            turns[turns.count - 1].at = max(0, routeInts.count - 1)
        }

        // Major roads first, then minor roads, until the point budget is used.
        var watchRoads: [WatchRoute.Road] = []
        var budget = maxRoadPoints
        let ordered = roads.filter { $0.major } + roads.filter { !$0.major }
        for road in ordered {
            let pts = road.points.map { project($0, origin: origin) }
            let idx = simplifyIndices(pts, tolerance: 5)
            guard idx.count >= 2, idx.count <= budget else { continue }
            budget -= idx.count
            watchRoads.append(WatchRoute.Road(major: road.major,
                                              points: idx.map { [Int(pts[$0].0.rounded()), Int(pts[$0].1.rounded())] }))
        }

        return WatchRoute(origin: origin,
                          totalMeters: Int(route.distance.rounded()),
                          durationSeconds: Int(route.duration.rounded()),
                          route: routeInts,
                          turns: turns,
                          roads: watchRoads)
    }

    /// Douglas-Peucker; returns the indices to keep (always the first and last point).
    static func simplifyIndices(_ pts: [(Double, Double)], tolerance: Double) -> [Int] {
        guard pts.count > 2 else { return Array(pts.indices) }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true
        keep[pts.count - 1] = true
        var stack: [(Int, Int)] = [(0, pts.count - 1)]
        while let segment = stack.popLast() {
            let (a, b) = segment
            guard b > a + 1 else { continue }
            var maxD = 0.0
            var maxI = a
            for i in (a + 1)..<b {
                let d = segmentDistance(pts[i], pts[a], pts[b])
                if d > maxD {
                    maxD = d
                    maxI = i
                }
            }
            if maxD > tolerance {
                keep[maxI] = true
                stack.append((a, maxI))
                stack.append((maxI, b))
            }
        }
        return keep.indices.filter { keep[$0] }
    }

    static func segmentDistance(_ p: (Double, Double), _ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let dx = b.0 - a.0
        let dy = b.1 - a.1
        let len2 = dx * dx + dy * dy
        var t = len2 > 0 ? ((p.0 - a.0) * dx + (p.1 - a.1) * dy) / len2 : 0
        t = max(0, min(1, t))
        let ex = a.0 + t * dx - p.0
        let ey = a.1 + t * dy - p.1
        return (ex * ex + ey * ey).squareRoot()
    }

    // MARK: Messages

    /// Message order: "start", then "turns", "route" and "roads" chunks, then "end".
    /// Each message is a compact JSON object; `k` numbers the chunks of one kind from 0.
    static func messages(for route: WatchRoute, routeId: Int) -> [String] {
        var body: [String] = []

        body += chunk(kind: "turns", key: "d", items: route.turns.map { turn in
            "[\(json(turn.direction)),\(turn.distance),\(turn.at),\(json(turn.street))]"
        })
        body += chunk(kind: "route", key: "p", items: route.route.map { "\($0[0]),\($0[1])" })
        body += chunk(kind: "roads", key: "r", items: route.roads.flatMap { road -> [String] in
            // A long road is split into pieces that fit a message; pieces overlap by one point.
            let cls = road.major ? 1 : 0
            var pieces: [String] = []
            var start = 0
            let perPiece = 60
            while start < road.points.count - 1 {
                let end = min(road.points.count, start + perPiece)
                let coords = road.points[start..<end].map { "\($0[0]),\($0[1])" }.joined(separator: ",")
                pieces.append("[\(cls),\(coords)]")
                start = end - 1
            }
            return pieces
        })

        let lat = String(format: "%.6f", route.origin.latitude)
        let lon = String(format: "%.6f", route.origin.longitude)
        var header = "{\"t\":\"start\",\"v\":\(formatVersion),\"id\":\(routeId)"
        header += ",\"o\":[\(lat),\(lon)]"
        header += ",\"m\":\(route.totalMeters),\"s\":\(route.durationSeconds),\"n\":\(body.count)"
        if !route.destinationName.isEmpty {
            header += ",\"dst\":" + json(String(route.destinationName.prefix(40)))
        }
        header += ",\"md\":\"\(route.mode)\""
        header += "}"
        return [header] + body + ["{\"t\":\"end\",\"id\":\(routeId)}"]
    }

    /// Greedily packs items into `{"t":kind,"k":i,key:[items]}` messages under the size limit.
    static func chunk(kind: String, key: String, items: [String]) -> [String] {
        var result: [String] = []
        var current: [String] = []
        func emit() {
            guard !current.isEmpty else { return }
            result.append("{\"t\":\"\(kind)\",\"k\":\(result.count),\"\(key)\":[\(current.joined(separator: ","))]}")
            current = []
        }
        for item in items {
            let overhead = 40 + kind.utf8.count
            let size = current.reduce(0) { $0 + $1.utf8.count + 1 } + item.utf8.count + overhead
            if size > maxMessageBytes && !current.isEmpty {
                emit()
            }
            current.append(item)
        }
        emit()
        return result
    }

    static func json(_ s: String) -> String {
        let data = (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
