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
        var cls: Int          // 0 minor ... 3 primary
        var points: [[Int]]
        var major: Bool { cls >= 2 }
    }

    /// A street name drawn along a stretch of its road (about 220 m), so it can follow curves.
    struct Label {
        var name: String
        var cls: Int
        var path: [[Int]]
    }

    var origin: CLLocationCoordinate2D
    var totalMeters: Int
    var durationSeconds: Int
    var route: [[Int]]
    var turns: [Turn]
    var roads: [Road]
    var names: [Label] = []
    /// River and lake outlines, clipped to the area around the route.
    var water: [[[Int]]] = []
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
    static let maxWaterPoints = 600
    static let maxLabels = 30

    // MARK: Projection

    static func project(_ c: CLLocationCoordinate2D, origin: CLLocationCoordinate2D) -> (Double, Double) {
        let x = (c.longitude - origin.longitude) * cos(origin.latitude * .pi / 180) * 111_320
        let y = (c.latitude - origin.latitude) * 110_540
        return (x, y)
    }

    // MARK: Building

    static func build(route: RouteResult, features: MapFeatures) -> WatchRoute? {
        let roads = features.roads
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

        // Bigger roads first, until the point budget is used.
        var watchRoads: [WatchRoute.Road] = []
        var budget = maxRoadPoints
        let ordered = roads.sorted { $0.cls > $1.cls }
        for road in ordered {
            let pts = road.points.map { project($0, origin: origin) }
            let idx = simplifyIndices(pts, tolerance: 8)
            guard idx.count >= 2, idx.count <= budget else { continue }
            budget -= idx.count
            watchRoads.append(WatchRoute.Road(cls: road.cls,
                                              points: idx.map { [Int(pts[$0].0.rounded()), Int(pts[$0].1.rounded())] }))
        }

        return WatchRoute(origin: origin,
                          totalMeters: Int(route.distance.rounded()),
                          durationSeconds: Int(route.duration.rounded()),
                          route: routeInts,
                          turns: turns,
                          roads: watchRoads,
                          names: labels(for: ordered, origin: origin, route: simple),
                          water: water(features.water, origin: origin, around: simple))
    }

    /// Street-name stretches: every ~260 m along each named road, a ~220 m piece of its line
    /// (at least 200 m from another label with the same name). Bigger roads win when over budget.
    static func labels(for roads: [RoadLine], origin: CLLocationCoordinate2D, route: [(Double, Double)]) -> [WatchRoute.Label] {
        var out: [WatchRoute.Label] = []
        var centres: [(String, Double, Double)] = []
        for road in roads {
            guard let raw = road.name, !raw.isEmpty else { continue }
            let name = String(raw.prefix(28))
            let pts = road.points.map { project($0, origin: origin) }
            var cumulative = [0.0]
            for i in 1..<pts.count {
                cumulative.append(cumulative[i - 1] + hypot(pts[i].0 - pts[i - 1].0, pts[i].1 - pts[i - 1].1))
            }
            let total = cumulative.last ?? 0
            guard total >= 60 else { continue }
            let window = min(220.0, total)
            var start = max(0, (total.truncatingRemainder(dividingBy: 260) - window) / 2)
            while start + window <= total + 0.1 {
                let piece = slice(pts, cumulative, from: start, to: start + window)
                start += 260
                guard piece.count >= 2 else { continue }
                let mid = piece[piece.count / 2]
                if centres.contains(where: { $0.0 == name && hypot($0.1 - mid.0, $0.2 - mid.1) < 200 }) { continue }
                centres.append((name, mid.0, mid.1))
                var idx = simplifyIndices(piece, tolerance: 4)
                if idx.count > 8 { idx = simplifyIndices(piece, tolerance: 10) }
                out.append(WatchRoute.Label(name: name, cls: road.cls,
                                            path: idx.prefix(8).map { [Int(piece[$0].0.rounded()), Int(piece[$0].1.rounded())] }))
            }
        }
        // Closest to the route first (that is where the watch looks), bigger roads break ties:
        // each class step counts like 40 m.
        func score(_ label: WatchRoute.Label) -> Double {
            let mid = label.path[label.path.count / 2]
            let p = (Double(mid[0]), Double(mid[1]))
            var best = Double.greatestFiniteMagnitude
            for i in 1..<max(2, route.count) where i < route.count {
                best = min(best, segmentDistance(p, route[i - 1], route[i]))
            }
            if route.count == 1 { best = hypot(p.0 - route[0].0, p.1 - route[0].1) }
            return best - Double(label.cls) * 40
        }
        return Array(out.map { ($0, score($0)) }.sorted { $0.1 < $1.1 }.prefix(maxLabels).map { $0.0 })
    }

    /// The part of a polyline between two distances along it.
    static func slice(_ pts: [(Double, Double)], _ cumulative: [Double], from a: Double, to b: Double) -> [(Double, Double)] {
        func at(_ d: Double) -> (Double, Double) {
            for i in 1..<pts.count where cumulative[i] >= d {
                let seg = cumulative[i] - cumulative[i - 1]
                let f = seg > 0 ? (d - cumulative[i - 1]) / seg : 0
                return (pts[i - 1].0 + (pts[i].0 - pts[i - 1].0) * f, pts[i - 1].1 + (pts[i].1 - pts[i - 1].1) * f)
            }
            return pts[pts.count - 1]
        }
        var out = [at(a)]
        for i in pts.indices where cumulative[i] > a && cumulative[i] < b { out.append(pts[i]) }
        out.append(at(b))
        return out
    }

    /// Water rings clipped to the route's bounding box (+400 m) and simplified at 10 m (more if a ring is too big).
    static func water(_ areas: [WaterArea], origin: CLLocationCoordinate2D, around route: [(Double, Double)]) -> [[[Int]]] {
        guard !route.isEmpty else { return [] }
        let margin = 400.0
        let minX = route.map { $0.0 }.min()! - margin, maxX = route.map { $0.0 }.max()! + margin
        let minY = route.map { $0.1 }.min()! - margin, maxY = route.map { $0.1 }.max()! + margin
        var out: [[[Int]]] = []
        var budget = maxWaterPoints
        for area in areas {
            var ring = area.points.map { project($0, origin: origin) }
            if let f = ring.first, let l = ring.last, f == l { ring.removeLast() }
            ring = clip(ring, minX: minX, maxX: maxX, minY: minY, maxY: maxY)
            guard ring.count >= 3 else { continue }
            // Each ring must fit in one message: simplify harder until it has at most 140 points.
            var tolerance = 10.0
            var idx = simplifyIndices(ring + [ring[0]], tolerance: tolerance).filter { $0 < ring.count }
            while idx.count > 140 && tolerance < 400 {
                tolerance *= 1.6
                idx = simplifyIndices(ring + [ring[0]], tolerance: tolerance).filter { $0 < ring.count }
            }
            guard idx.count >= 3, idx.count <= budget else { continue }
            budget -= idx.count
            out.append(idx.map { [Int(ring[$0].0.rounded()), Int(ring[$0].1.rounded())] })
        }
        return out
    }

    /// Sutherland-Hodgman clipping of a polygon against an axis-aligned rectangle.
    static func clip(_ poly: [(Double, Double)], minX: Double, maxX: Double, minY: Double, maxY: Double) -> [(Double, Double)] {
        func clipEdge(_ pts: [(Double, Double)], inside: ((Double, Double)) -> Bool,
                      cross: ((Double, Double), (Double, Double)) -> (Double, Double)) -> [(Double, Double)] {
            guard let last = pts.last else { return [] }
            var out: [(Double, Double)] = []
            var prev = last
            for cur in pts {
                if inside(cur) {
                    if !inside(prev) { out.append(cross(prev, cur)) }
                    out.append(cur)
                } else if inside(prev) {
                    out.append(cross(prev, cur))
                }
                prev = cur
            }
            return out
        }
        func atX(_ x: Double) -> ((Double, Double), (Double, Double)) -> (Double, Double) {
            { a, b in let t = (x - a.0) / (b.0 - a.0); return (x, a.1 + (b.1 - a.1) * t) }
        }
        func atY(_ y: Double) -> ((Double, Double), (Double, Double)) -> (Double, Double) {
            { a, b in let t = (y - a.1) / (b.1 - a.1); return (a.0 + (b.0 - a.0) * t, y) }
        }
        var p = clipEdge(poly, inside: { $0.0 >= minX }, cross: atX(minX))
        p = clipEdge(p, inside: { $0.0 <= maxX }, cross: atX(maxX))
        p = clipEdge(p, inside: { $0.1 >= minY }, cross: atY(minY))
        p = clipEdge(p, inside: { $0.1 <= maxY }, cross: atY(maxY))
        return p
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
        let nameMessages = chunk(kind: "names", key: "d", items: route.names.map { label in
            var z = ""
            var prev = (0, 0)
            for p in label.path {
                z += encodeInt(p[0] - prev.0) + encodeInt(p[1] - prev.1)
                prev = (p[0], p[1])
            }
            return "[\(json(label.name)),\(label.cls),\"\(z)\"]"
        }, routeId: routeId)
        let waterMessages = encodeWater(route.water, routeId: routeId)
        let end: String = "{\"t\":\"end\",\"id\":\(routeId)}"
        var all: [String] = [header]
        all.append(contentsOf: turnMessages)
        all.append(contentsOf: routeMessages)
        all.append(end)
        all.append(contentsOf: roadMessages)
        all.append(contentsOf: nameMessages)
        all.append(contentsOf: waterMessages)
        return all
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
                pieces.append((min(3, max(0, road.cls)), road.points[start..<end]))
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

    /// Water rings: enc(count) then count × (dx, dy); running position per message, as for roads.
    static func encodeWater(_ rings: [[[Int]]], routeId: Int) -> [String] {
        var messages: [String] = []
        var z = ""
        var prev = (0, 0)
        func encode(_ ring: [[Int]], from start: (Int, Int)) -> (String, (Int, Int)) {
            var out = encodeInt(ring.count)
            var p = start
            for point in ring {
                out += encodeInt(point[0] - p.0) + encodeInt(point[1] - p.1)
                p = (point[0], point[1])
            }
            return (out, p)
        }
        func emit() {
            guard !z.isEmpty else { return }
            messages.append("{\"t\":\"water\",\"id\":\(routeId),\"k\":\(messages.count),\"z\":\"\(z)\"}")
            z = ""
            prev = (0, 0)
        }
        for ring in rings {
            var (text, last) = encode(ring, from: prev)
            if z.count + text.count > encodedBudget {
                emit()
                (text, last) = encode(ring, from: (0, 0))
            }
            // A single ring larger than one message is skipped (rings are capped well below this).
            guard text.count <= encodedBudget else { continue }
            z += text
            prev = last
        }
        emit()
        return messages
    }

    /// Greedily packs items into `{"t":kind,"k":i,key:[items]}` messages under the size limit.
    static func chunk(kind: String, key: String, items: [String], routeId: Int? = nil) -> [String] {
        let idPart = routeId.map { ",\"id\":\($0)" } ?? ""
        var result: [String] = []
        var current: [String] = []
        func emit() {
            guard !current.isEmpty else { return }
            result.append("{\"t\":\"\(kind)\"\(idPart),\"k\":\(result.count),\"\(key)\":[\(current.joined(separator: ","))]}")
            current = []
        }
        for item in items {
            let overhead = 56 + kind.utf8.count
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
