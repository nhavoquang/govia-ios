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
    /// Travel mode for the watch ETA: "moto" or "car".
    var mode = "moto"
}

/// Converts a route into the watch format and splits it into small JSON messages.
/// Wear Engine on iOS only sends short messages (about 1 KB), so every message stays under `maxMessageBytes`.
enum WatchPacker {
    static let maxMessageBytes = 900
    static let formatVersion = 2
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
            let idx = simplifyIndices(pts, tolerance: 8)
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

    /// Format v2 (docs/watch-protocol.md). Order: start, turns, route, end, then roads.
    /// The watch can show the preview and start as soon as "end" arrives; roads only add map detail.
    /// `start.n` counts turns + route messages (roads are not counted).
    static func messages(for route: WatchRoute, routeId: Int) -> [String] {
        let turnMessages = chunk(kind: "turns", key: "d", items: route.turns.map { turn in
            "[\(json(turn.direction)),\(turn.distance),\(turn.at),\(json(turn.street))]"
        })
        let routeMessages = encodeRoute(route.route)
        let roadMessages = encodeRoads(route.roads, routeId: routeId)

        let lat = String(format: "%.6f", route.origin.latitude)
        let lon = String(format: "%.6f", route.origin.longitude)
        var header = "{\"t\":\"start\",\"v\":\(formatVersion),\"id\":\(routeId)"
        header += ",\"o\":[\(lat),\(lon)]"
        header += ",\"m\":\(route.totalMeters),\"s\":\(route.durationSeconds)"
        header += ",\"n\":\(turnMessages.count + routeMessages.count)"
        if !route.destinationName.isEmpty {
            header += ",\"dst\":" + json(String(route.destinationName.prefix(40)))
        }
        header += ",\"md\":\"\(route.mode)\""
        header += "}"
        return [header] + turnMessages + routeMessages + ["{\"t\":\"end\",\"id\":\(routeId)}"] + roadMessages
    }

    // MARK: Compact integers (zigzag + 5-bit varint, 64-char alphabet)

    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_")
    /// Room left for "z" content after the JSON wrapper of a message.
    private static let encodedBudget = maxMessageBytes - 64

    static func encodeInt(_ value: Int) -> String {
        var z = value >= 0 ? 2 * value : -2 * value - 1
        var out = ""
        while z >= 32 {
            out.append(alphabet[(z % 32) + 32])
            z /= 32
        }
        out.append(alphabet[z])
        return out
    }

    /// Route points as deltas; the running position restarts at (0,0) in every message.
    static func encodeRoute(_ points: [[Int]]) -> [String] {
        var messages: [String] = []
        var z = ""
        var prev = (0, 0)
        func emit() {
            guard !z.isEmpty else { return }
            messages.append("{\"t\":\"route\",\"k\":\(messages.count),\"z\":\"\(z)\"}")
            z = ""
            prev = (0, 0)
        }
        for p in points {
            var piece = encodeInt(p[0] - prev.0) + encodeInt(p[1] - prev.1)
            if z.count + piece.count > encodedBudget {
                emit()
                piece = encodeInt(p[0]) + encodeInt(p[1])
            }
            z += piece
            prev = (p[0], p[1])
        }
        emit()
        return messages
    }

    /// Roads as class, count, then deltas. One running position per message, carried across roads.
    /// Long roads are split into pieces of at most 30 points that overlap by one point.
    static func encodeRoads(_ roads: [WatchRoute.Road], routeId: Int) -> [String] {
        var pieces: [(Int, ArraySlice<[Int]>)] = []
        for road in roads where road.points.count >= 2 {
            var start = 0
            while start < road.points.count - 1 {
                let end = min(road.points.count, start + 30)
                pieces.append((road.major ? 1 : 0, road.points[start..<end]))
                start = end - 1
            }
        }

        var messages: [String] = []
        var z = ""
        var prev = (0, 0)
        func encode(_ piece: (Int, ArraySlice<[Int]>), from start: (Int, Int)) -> (String, (Int, Int)) {
            var out = encodeInt(piece.0) + encodeInt(piece.1.count)
            var p = start
            for point in piece.1 {
                out += encodeInt(point[0] - p.0) + encodeInt(point[1] - p.1)
                p = (point[0], point[1])
            }
            return (out, p)
        }
        func emit() {
            guard !z.isEmpty else { return }
            messages.append("{\"t\":\"roads\",\"id\":\(routeId),\"k\":\(messages.count),\"z\":\"\(z)\"}")
            z = ""
            prev = (0, 0)
        }
        for piece in pieces {
            var (text, last) = encode(piece, from: prev)
            if z.count + text.count > encodedBudget {
                emit()
                (text, last) = encode(piece, from: (0, 0))
            }
            z += text
            prev = last
        }
        emit()
        return messages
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
