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

    /// A street name drawn along a stretch of its road (about 400 m), so it can follow curves.
    struct Label {
        var name: String
        var cls: Int
        var path: [[Int]]
    }

    struct Place {
        var kind: String
        var name: String
        var x: Int
        var y: Int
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
    /// Parks, grass and woods, same format as water.
    var green: [[[Int]]] = []
    /// Area names and landmarks: kind ("a" area, "h" hospital, "f" fuel, "s" school, "m" market, "p" park, "l" landmark).
    var places: [Place] = []
    /// Speed limits along the route: [metres from the start of `route`, km/h], 0 = unknown. Only changes are listed.
    var speeds: [[Int]] = []
    var destinationName = ""
    /// Travel mode for the watch ETA: "moto" or "car".
    var mode = "moto"
    /// Wrist Angle Offset in degrees [-60, +60].
    var wristOffsetDeg = 0
}

/// Converts a route into the watch format and splits it into small JSON messages.
/// Wear Engine on iOS only sends short messages (about 1 KB), so every message stays under `maxMessageBytes`.
enum WatchPacker {
    static let maxMessageBytes = 900
    static let formatVersion = 2
    /// Budget for road coordinates sent to the watch (the lite JS heap is small).
    static let maxRoadPoints = 2500
    static let maxWaterPoints = 600
    static let maxGreenPoints = 500
    static let maxLabels = 60
    static let maxPlaces = 8
    /// Area names (phường, khu) are only a hint; street names matter more.
    static let maxAreas = 3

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

        let (watchRoads, keptRoads) = fitRoads(roads, origin: origin)

        return WatchRoute(origin: origin,
                          totalMeters: Int(route.distance.rounded()),
                          durationSeconds: Int(route.duration.rounded()),
                          route: routeInts,
                          turns: turns,
                          roads: watchRoads,
                          // Names only for roads the watch will draw, so no name floats over an empty spot.
                          names: labels(for: keptRoads, origin: origin, route: simple),
                          water: water(features.water, origin: origin, around: simple),
                          green: water(features.green, origin: origin, around: simple, margin: 250, maxPoints: maxGreenPoints),
                          places: places(features.places, origin: origin, route: simple),
                          speeds: speedLimits(along: simple, roads: roads, origin: origin))
    }

    // MARK: Speed limits

    /// Walks the route every 20 m and takes the limit of the nearest parallel road (within 12 m)
    /// that has one. A new value must hold for two samples in a row, so crossings do not flicker.
    static func speedLimits(along route: [(Double, Double)], roads: [RoadLine], origin: CLLocationCoordinate2D) -> [[Int]] {
        let limited = roads.compactMap { road -> ([(Double, Double)], Int)? in
            guard let limit = road.maxspeed, road.points.count >= 2 else { return nil }
            return (road.points.map { project($0, origin: origin) }, limit)
        }
        guard route.count >= 2, !limited.isEmpty else { return [] }

        var samples: [(Double, Int)] = []   // (metres along, km/h or 0)
        var along = 0.0
        for i in 1..<route.count {
            let a = route[i - 1], b = route[i]
            let len = hypot(b.0 - a.0, b.1 - a.1)
            guard len > 0.5 else { continue }
            let ux = (b.0 - a.0) / len, uy = (b.1 - a.1) / len
            var d = 0.0
            while d < len {
                let p = (a.0 + ux * d, a.1 + uy * d)
                var best = 12.0
                var value = 0
                for (pts, limit) in limited {
                    for j in 1..<pts.count {
                        let dist = segmentDistance(p, pts[j - 1], pts[j])
                        guard dist < best else { continue }
                        let sx = pts[j].0 - pts[j - 1].0, sy = pts[j].1 - pts[j - 1].1
                        let sl = hypot(sx, sy)
                        guard sl > 0.5, abs((sx * ux + sy * uy) / sl) > 0.8 else { continue }
                        best = dist
                        value = limit
                    }
                }
                samples.append((along + d, value))
                d += 20
            }
            along += len
        }

        var out: [[Int]] = []
        var current = -1
        for k in samples.indices {
            let v = samples[k].1
            guard v != current else { continue }
            let holds = k + 1 >= samples.count || samples[k + 1].1 == v
            guard holds || current == -1 else { continue }
            current = v
            out.append([Int(samples[k].0.rounded()), v])
        }
        if out.count == 1 && out[0][1] == 0 { return [] }
        return out
    }

    // MARK: Places

    /// Places within 600 m (areas) or 200 m (landmarks) of the route, nearest first, one per name.
    static func places(_ all: [MapPlace], origin: CLLocationCoordinate2D, route: [(Double, Double)]) -> [WatchRoute.Place] {
        guard !route.isEmpty else { return [] }
        var seen = Set<String>()
        var scored: [(WatchRoute.Place, Double)] = []
        for place in all {
            let name = String(place.name.prefix(24))
            guard !name.isEmpty, seen.insert(place.kind + name).inserted else { continue }
            let p = project(place.location, origin: origin)
            var best = hypot(p.0 - route[0].0, p.1 - route[0].1)
            for i in 1..<route.count { best = min(best, segmentDistance(p, route[i - 1], route[i])) }
            guard best <= (place.kind == "a" ? 600 : 200) else { continue }
            // Areas give the most orientation, so they get a 150 m head start.
            scored.append((WatchRoute.Place(kind: place.kind, name: name, x: Int(p.0.rounded()), y: Int(p.1.rounded())),
                           best - (place.kind == "a" ? 150 : 0)))
        }
        var areas = 0
        var out: [WatchRoute.Place] = []
        for (place, _) in scored.sorted(by: { $0.1 < $1.1 }) where out.count < maxPlaces {
            if place.kind == "a" {
                guard areas < maxAreas else { continue }
                areas += 1
            }
            out.append(place)
        }
        return out
    }

    /// Bigger roads first, until the point budget is used. Returns the packed roads and the source
    /// roads that made it in (labels must only use these).
    static func fitRoads(_ roads: [RoadLine], origin: CLLocationCoordinate2D,
                         budget maxPoints: Int = maxRoadPoints) -> ([WatchRoute.Road], [RoadLine]) {
        var packed: [WatchRoute.Road] = []
        var kept: [RoadLine] = []
        var budget = maxPoints
        for road in roads.sorted(by: { $0.cls > $1.cls }) {
            let pts = road.points.map { project($0, origin: origin) }
            let idx = simplifyIndices(pts, tolerance: 8)
            guard idx.count >= 2, idx.count <= budget else { continue }
            budget -= idx.count
            packed.append(WatchRoute.Road(cls: road.cls,
                                          points: idx.map { [Int(pts[$0].0.rounded()), Int(pts[$0].1.rounded())] }))
            kept.append(road)
        }
        return (packed, kept)
    }

    /// Street-name stretches: every ~450 m along each named street (ways with the same name joined), a ~400 m piece of its line
    /// (at least 300 m from another label with the same name). Bigger roads win when over budget.
    static func labels(for roads: [RoadLine], origin: CLLocationCoordinate2D, route: [(Double, Double)]) -> [WatchRoute.Label] {
        var out: [WatchRoute.Label] = []
        var centres: [(String, Double, Double)] = []
        // OSM splits one street into many short ways; join them first so long names have room.
        for road in joinNamed(roads) {
            guard let raw = road.name, !raw.isEmpty else { continue }
            let name = String(raw.prefix(28))
            let pts = road.points.map { project($0, origin: origin) }
            var cumulative = [0.0]
            for i in 1..<pts.count {
                cumulative.append(cumulative[i - 1] + hypot(pts[i].0 - pts[i - 1].0, pts[i].1 - pts[i - 1].1))
            }
            let total = cumulative.last ?? 0
            guard total >= 35 else { continue }
            let window = min(400.0, total)
            // Centre the first stretch where the street comes closest to the route (that is where the
            // watch looks), then repeat every 450 m both ways.
            var nearest = 0.0, nearestD = Double.greatestFiniteMagnitude
            for (i, p) in pts.enumerated() {
                var d = Double.greatestFiniteMagnitude
                for j in 1..<max(2, route.count) where j < route.count { d = min(d, segmentDistance(p, route[j - 1], route[j])) }
                if d < nearestD { nearestD = d; nearest = cumulative[i] }
            }
            let first = min(max(0, nearest - window / 2), total - window)
            var starts: [Double] = [first]
            var a = first - 450
            while a >= -window / 2 { starts.append(max(0, a)); a -= 450 }
            a = first + 450
            while a + window / 2 <= total { starts.append(min(a, total - window)); a += 450 }
            for start in starts {
                let piece = slice(pts, cumulative, from: start, to: start + window)
                guard piece.count >= 2 else { continue }
                let mid = piece[piece.count / 2]
                if centres.contains(where: { $0.0 == name && hypot($0.1 - mid.0, $0.2 - mid.1) < 300 }) { continue }
                centres.append((name, mid.0, mid.1))
                // At most 10 points, but always the WHOLE stretch: loosen the simplification instead of cutting it short.
                var idx = simplifyIndices(piece, tolerance: 4)
                var tolerance = 8.0
                while idx.count > 10 && tolerance <= 64 {
                    idx = simplifyIndices(piece, tolerance: tolerance)
                    tolerance *= 2
                }
                if idx.count > 10 {
                    idx = (0..<10).map { idx[$0 * (idx.count - 1) / 9] }
                }
                out.append(WatchRoute.Label(name: name, cls: road.cls,
                                            path: idx.map { [Int(piece[$0].0.rounded()), Int(piece[$0].1.rounded())] }))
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

    /// Chains named ways that share an end point (within 2 m) into one line per stretch of street.
    /// The joined line keeps the biggest class of its parts. Unnamed roads are dropped.
    static func joinNamed(_ roads: [RoadLine]) -> [RoadLine] {
        func near(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
            abs(a.latitude - b.latitude) < 0.000018 && abs(a.longitude - b.longitude) < 0.000019
        }
        var byName: [String: [RoadLine]] = [:]
        var order: [String] = []
        for road in roads {
            guard let name = road.name, !name.isEmpty, road.points.count >= 2 else { continue }
            if byName[name] == nil { order.append(name) }
            byName[name, default: []].append(road)
        }
        var out: [RoadLine] = []
        for name in order {
            var pool = byName[name] ?? []
            while !pool.isEmpty {
                var line = pool.removeFirst()
                var grew = true
                while grew {
                    grew = false
                    for i in pool.indices {
                        let other = pool[i]
                        let a = line.points, b = other.points
                        var joined: [CLLocationCoordinate2D]?
                        if near(a.last!, b.first!) { joined = a + b.dropFirst() }
                        else if near(a.last!, b.last!) { joined = a + b.reversed().dropFirst() }
                        else if near(a.first!, b.last!) { joined = b + a.dropFirst() }
                        else if near(a.first!, b.first!) { joined = b.reversed() + a.dropFirst() }
                        if let joined {
                            line.points = joined
                            line.cls = max(line.cls, other.cls)
                            pool.remove(at: i)
                            grew = true
                            break
                        }
                    }
                }
                out.append(line)
            }
        }
        // Keep the original "bigger roads first" order.
        return out.sorted { $0.cls > $1.cls }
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
    static func water(_ areas: [WaterArea], origin: CLLocationCoordinate2D, around route: [(Double, Double)],
                      margin: Double = 400, maxPoints: Int = maxWaterPoints) -> [[[Int]]] {
        guard !route.isEmpty else { return [] }
        let minX = route.map { $0.0 }.min()! - margin, maxX = route.map { $0.0 }.max()! + margin
        let minY = route.map { $0.1 }.min()! - margin, maxY = route.map { $0.1 }.max()! + margin
        var out: [[[Int]]] = []
        var budget = maxPoints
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
        if route.wristOffsetDeg != 0 {
            header += ",\"wo\":\(route.wristOffsetDeg)"
        }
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
        let greenMessages = encodeWater(route.green, routeId: routeId, kind: "green")
        let speedMessages = chunk(kind: "spd", key: "d", items: route.speeds.map { "[\($0[0]),\($0[1])]" }, routeId: routeId)
        let placeMessages = chunk(kind: "places", key: "d", items: route.places.map { place in
            "[\(json(place.kind)),\(place.x),\(place.y),\(json(place.name))]"
        }, routeId: routeId)
        let end: String = "{\"t\":\"end\",\"id\":\(routeId)}"
        var all: [String] = [header]
        all.append(contentsOf: turnMessages)
        all.append(contentsOf: routeMessages)
        all.append(end)
        // Speed limits first: they matter while driving; the rest only adds map detail.
        all.append(contentsOf: speedMessages)
        all.append(contentsOf: roadMessages)
        all.append(contentsOf: nameMessages)
        all.append(contentsOf: waterMessages)
        all.append(contentsOf: greenMessages)
        all.append(contentsOf: placeMessages)
        return all
    }

    /// Ultra-compact initial BLE payload for real LiteOS watches (64 KB JS heap):
    /// respects `roadDetail` (0 = Light: <= 45 main road pts, 0 water; 1 = Medium: <= 90 pts, 0 water;
    /// 2 = Full: <= 160 pts, <= 50 water pts) and caps route at <= 120 vertices so transfer is 4-6 tiny packets
    /// (~1.2-1.8 KB) and never OOMs or triggers Watchdog kills during route handoff.
    /// - Parameter lineOnly: no roads or water: the map comes as pictures.
    static func slimMessages(for route: WatchRoute, routeId: Int, roadDetail: Int = 0, lineOnly: Bool = false) -> [String] {
        messages(for: slimRoute(route, roadDetail: roadDetail, lineOnly: lineOnly), routeId: routeId)
    }

    /// A route for the watch's big picture page while it is open, ready to use there: `{"t":"rt","id":N,"k":part,"n":parts}`
    /// with the route itself ("r") in the first part, and points ("p") and turns ("d") spread over all of them.
    static func openPageMessages(for route: WatchRoute, routeId: Int) -> [String] {
        let slim = slimRoute(route, roadDetail: 0, lineOnly: true)
        var turns = slim.turns
        if turns.last?.direction != "arrive" {
            turns.append(.init(direction: "arrive", distance: 0, street: "", at: max(0, slim.route.count - 1)))
        }
        let seconds = Double(route.durationSeconds), meters = Double(route.totalMeters)
        let pace = seconds > 0 && meters > 0 ? meters / (seconds / 60) : 420
        let head = String(format: "\"r\":{\"id\":%d,\"origin\":[%.6f,%.6f],\"mode\":\"%@\",\"metersPerMinute\":%.1f,\"wo\":%d,\"fromPhone\":true,\"route\":[],\"turns\":[],\"destination\":",
                          routeId, route.origin.latitude, route.origin.longitude, route.mode == "car" ? "car" : "moto", pace, route.wristOffsetDeg)
            + json(String(route.destinationName.prefix(40))) + "}"
        // Wear Engine refuses messages over 1028 bytes.
        let limit = 900
        var parts: [(points: [String], turns: [String], size: Int)] = [(points: [], turns: [], size: head.utf8.count)]
        func room(for item: String) {
            if parts[parts.count - 1].size + item.utf8.count + 1 > limit { parts.append((points: [], turns: [], size: 0)) }
            parts[parts.count - 1].size += item.utf8.count + 1
        }
        for p in slim.route {
            let item = "[\(p[0]),\(p[1])]"
            room(for: item)
            parts[parts.count - 1].points.append(item)
        }
        for t in turns {
            let item = "{\"direction\":\(json(t.direction)),\"distance\":\(t.distance),\"at\":\(t.at),\"street\":\(json(t.street))}"
            room(for: item)
            parts[parts.count - 1].turns.append(item)
        }
        return parts.enumerated().map { k, part in
            "{\"t\":\"rt\",\"id\":\(routeId),\"k\":\(k),\"n\":\(parts.count),\"p\":[\(part.points.joined(separator: ","))],\"d\":[\(part.turns.joined(separator: ","))]"
                + (k == 0 ? "," + head : "") + "}"
        }
    }

    static func slimRoute(_ route: WatchRoute, roadDetail: Int, lineOnly: Bool) -> WatchRoute {
        var slim = route
        slim.names = []
        slim.green = []
        slim.speeds = []
        slim.places = []

        // Cap route polyline at ~120 vertices so watch JSON + JS heap stays tiny even during mid-ride reroutes.
        let maxRoutePts = 120
        if slim.route.count > maxRoutePts {
            let pts = slim.route.map { (Double($0[0]), Double($0[1])) }
            var tol = 10.0
            var keep = simplifyIndices(pts, tolerance: tol)
            while keep.count > maxRoutePts && tol < 350 {
                tol *= 1.6
                keep = simplifyIndices(pts, tolerance: tol)
            }
            if keep.count > maxRoutePts {
                keep = (0..<maxRoutePts).map { keep[$0 * (keep.count - 1) / (maxRoutePts - 1)] }
            }
            // Ensure every turn vertex index is preserved or snapped forward monotonically.
            var searchFrom = 0
            slim.turns = slim.turns.map { turn in
                var t = turn
                let origIdx = min(max(0, turn.at), slim.route.count - 1)
                var best = searchFrom
                var bestDist = Int.max
                for (k, keptIdx) in keep.enumerated() where k >= searchFrom {
                    let d = abs(keptIdx - origIdx)
                    if d < bestDist {
                        bestDist = d
                        best = k
                    }
                }
                searchFrom = best
                t.at = best
                return t
            }
            if !slim.turns.isEmpty, slim.turns[slim.turns.count - 1].direction == "arrive" {
                slim.turns[slim.turns.count - 1].at = max(0, keep.count - 1)
            }
            slim.route = keep.map { slim.route[$0] }
        }

        if lineOnly {
            slim.roads = []
            slim.water = []
            return slim
        }

        // Respect roadDetail on initial route payload (no water polygons in Light/Medium to avoid heavy fillStrips).
        let minCls = roadDetail == 0 ? 2 : (roadDetail == 1 ? 1 : 0)
        var roadBudget = roadDetail == 0 ? 45 : (roadDetail == 1 ? 90 : 160)
        let startPt = route.route.first ?? [0, 0]
        let sx = Double(startPt[0]), sy = Double(startPt[1])
        let rankedRoads = route.roads.filter { $0.cls >= minCls }.sorted { a, b in
            func score(_ r: WatchRoute.Road) -> Double {
                var d = Double.greatestFiniteMagnitude
                for p in r.points { d = min(d, hypot(Double(p[0]) - sx, Double(p[1]) - sy)) }
                let nearBonus = d < 400 ? -1000.0 : 0.0
                return nearBonus + d - Double(r.cls) * 180
            }
            return score(a) < score(b)
        }
        var keptRoads: [WatchRoute.Road] = []
        for r in rankedRoads where r.points.count >= 2 && r.points.count <= roadBudget {
            roadBudget -= r.points.count
            keptRoads.append(r)
        }
        slim.roads = keptRoads

        var keptWater: [[[Int]]] = []
        if roadDetail >= 2 {
            var waterBudget = 50
            for w in route.water where w.count >= 3 && w.count <= waterBudget {
                waterBudget -= w.count
                keptWater.append(w)
            }
        }
        slim.water = keptWater
        return slim
    }

    // MARK: Live Streaming (`pos` & `vp`) & Off-Route / Reroute Geometry

    /// Compact <= 120-byte live GPS packet (`{"t":"pos","id":N,"seq":S,"ts":T,"ll":[lat,lon],"v":kmh,"h":deg,"a":acc,"off":0}`).
    /// Includes 250-350 ms forward lookahead when `accuracy <= 15 m` and `speed >= 15 km/h` (~4.17 m/s),
    /// and locks heading when `< 7 km/h` so the map never jitters at traffic lights.
    static func positionMessage(location: CLLocation, routeId: Int, seq: Int = 1,
                                lockedHeading: Int? = nil, off: Int = 0,
                                anchor: (Int, Int)? = nil, tsMs: Int64? = nil,
                                sl: Int = 0, nsl: Int = 0, mode: Int = 0,
                                traveledM: Int? = nil, turnDistM: Int? = nil,
                                turnName: String? = nil,
                                alertKind: Int = 0, alertDist: Int = 0,
                                ext1: String? = nil, ext1Color: Int = 0,
                                ext2: String? = nil, ext2Color: Int = 0) -> String {
        let kmhRaw = location.speed >= 0 ? location.speed * 3.6 : 0
        let kmh = Int(kmhRaw.rounded())
        let acc = max(1, Int(location.horizontalAccuracy.rounded()))
        var latVal = location.coordinate.latitude
        var lonVal = location.coordinate.longitude

        let heading: Int
        if kmhRaw < 7.0 {
            heading = lockedHeading ?? (location.course >= 0 ? Int(location.course.rounded()) % 360 : -1)
        } else if location.course >= 0 {
            heading = Int(location.course.rounded()) % 360
        } else {
            heading = lockedHeading ?? -1
        }

        // Lookahead ~300 ms along course at >= 15 km/h when GPS is sharp (<= 15 m).
        if location.horizontalAccuracy > 0 && location.horizontalAccuracy <= 15 && kmhRaw >= 15.0 && heading >= 0 {
            let aheadMeters = location.speed * 0.30
            let rad = Double(heading) * .pi / 180
            let dx = sin(rad) * aheadMeters
            let dy = cos(rad) * aheadMeters
            latVal += dy / 110_540
            lonVal += dx / (cos(latVal * .pi / 180) * 111_320)
        }

        // 5 decimals = 1.1 m precision, keeps JSON well under 120 bytes even with anchor.
        let lat = String(format: "%.5f", latVal)
        let lon = String(format: "%.5f", lonVal)
        let ts = tsMs ?? Int64(location.timestamp.timeIntervalSince1970.rounded())
        var msg = "{\"t\":\"pos\",\"id\":\(routeId),\"seq\":\(seq),\"ts\":\(ts),\"ll\":[\(lat),\(lon)],\"v\":\(kmh),\"h\":\(heading),\"a\":\(acc),\"off\":\(off)"
        if let traveledM, off == 0 { msg += ",\"s\":\(traveledM)" }
        if let turnDistM, off == 0 { msg += ",\"td\":\(max(0, turnDistM))" }
        if let anchor {
            msg += ",\"an\":[\(anchor.0),\(anchor.1)]"
        }
        if sl > 0 { msg += ",\"sl\":\(sl)" }
        if nsl > 0 && nsl != sl { msg += ",\"nsl\":\(nsl)" }
        if alertKind > 0 { msg += ",\"al\":\(alertKind),\"ad\":\(max(0, alertDist))" }
        if mode != 0 { msg += ",\"m\":\(mode)" }
        if let ext1, !ext1.isEmpty {
            let s1 = Self.trimWholeWords(ext1, maxChars: 18)
            let c = msg + ",\"e1\":" + json(s1) + (ext1Color > 0 ? ",\"c1\":\(min(3, ext1Color))" : "")
            if c.utf8.count < 134 { msg = c }
        }
        if let ext2, !ext2.isEmpty {
            let s2 = Self.trimWholeWords(ext2, maxChars: 18)
            let c = msg + ",\"e2\":" + json(s2) + (ext2Color > 0 ? ",\"c2\":\(min(3, ext2Color))" : "")
            if c.utf8.count < 134 { msg = c }
        }
        if let turnName, !turnName.isEmpty {
            let shortTn = Self.trimWholeWords(turnName, maxChars: 28)
            let candidate = msg + ",\"tn\":" + json(shortTn) + "}"
            if candidate.utf8.count <= 135 {
                return candidate
            }
        }
        msg += "}"
        return msg
    }

    /// Returns current speed limit `sl`, upcoming `nsl` (within 150 m), and distance to change.
    static func speedLimitInfo(at traveled: Double, speeds: [[Int]]) -> (sl: Int, nsl: Int, distToChange: Double) {
        guard !speeds.isEmpty else { return (0, 0, .greatestFiniteMagnitude) }
        var cur = 0
        var next = 0
        var dist = Double.greatestFiniteMagnitude
        for entry in speeds where entry.count >= 2 {
            let s = Double(entry[0])
            if s <= traveled {
                cur = entry[1]
            } else {
                next = entry[1]
                dist = s - traveled
                break
            }
        }
        // Before the first entry (e.g. at traveled == 0 when first sample is at 20-40 m), use its limit.
        if cur == 0, let first = speeds.first(where: { $0.count >= 2 && $0[1] > 0 }) {
            cur = first[1]
        }
        return (cur, dist <= 150 ? next : 0, dist)
    }

    /// Fallback speed-limit profile along `route` inferred from road class when OSM/MVT has no `maxspeed` tag:
    /// primary/trunk (cls 3) -> 60 km/h, secondary/tertiary (cls 2) -> 50 km/h, residential (cls 1) -> 40 km/h.
    static func inferredSpeedLimits(along route: [[Int]], roads: [RoadLine], origin: CLLocationCoordinate2D) -> [[Int]] {
        guard route.count >= 2 else { return [] }
        let fallbackRoads = roads.compactMap { r -> RoadLine? in
            guard r.points.count >= 2, r.cls >= 1 else { return nil }
            let lim = r.maxspeed ?? (r.cls >= 3 ? 60 : (r.cls == 2 ? 50 : 40))
            return RoadLine(cls: r.cls, name: r.name, points: r.points, maxspeed: lim)
        }
        let pts = route.map { (Double($0[0]), Double($0[1])) }
        let computed = speedLimits(along: pts, roads: fallbackRoads, origin: origin)
        return computed.isEmpty ? [[0, 50]] : computed
    }

    /// Encodes a short polyline (`<= 35` points, relative to `origin`) as delta `z` string for `grey`.
    static func encodeDeltaPath(_ points: [[Int]]) -> String {
        var z = ""
        var prev = (0, 0)
        for p in points.prefix(35) {
            z += encodeInt(p[0] - prev.0) + encodeInt(p[1] - prev.1)
            prev = (p[0], p[1])
        }
        return z
    }

    /// Projects `(x, y)` onto `route` (`[[Int]]` in metres from `origin`), returning `(nearestX, nearestY, distance, segIndex, headingDeg)`.
    static func snapPoint(_ p: (Double, Double), to route: [[Int]]) -> (x: Double, y: Double, dist: Double, seg: Int, headingDeg: Double)? {
        guard route.count >= 2 else { return nil }
        var bestDist = Double.greatestFiniteMagnitude
        var bx = Double(route[0][0]), by = Double(route[0][1])
        var bestSeg = 0
        for i in 0..<(route.count - 1) {
            let ax = Double(route[i][0]), ay = Double(route[i][1])
            let cx = Double(route[i + 1][0]), cy = Double(route[i + 1][1])
            let dx = cx - ax, dy = cy - ay
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, ((p.0 - ax) * dx + (p.1 - ay) * dy) / len2)) : 0
            let qx = ax + dx * t, qy = ay + dy * t
            let d = hypot(p.0 - qx, p.1 - qy)
            if d < bestDist {
                bestDist = d
                bx = qx; by = qy
                bestSeg = i
            }
        }
        let s0 = route[bestSeg], s1 = route[bestSeg + 1]
        let hRad = atan2(Double(s1[0] - s0[0]), Double(s1[1] - s0[1]))
        var hDeg = hRad * 180 / .pi
        if hDeg < 0 { hDeg += 360 }
        return (bx, by, bestDist, bestSeg, hDeg)
    }

    enum RerouteCase {
        /// Case A: New route intersects or rejoins old route, or loops back near deviation start.
        case rejoinOldRoute(anchor: (Int, Int), grey: [[Int]])
        /// Case B: New route branches cleanly away without intersecting or returning to old route.
        case branchNewDirection(anchor: (Int, Int))
    }

    /// Classifies a newly calculated route against the previous route (`oldCoords`) and `deviationOrigin`:
    /// - Case A: finds the earliest crossing / rejoin (< 25 m) between `newCoords` (beyond the first 35 m) and `oldCoords`,
    ///   or if `newCoords` loops back within 45 m of `deviationOrigin`, extracts `<= 35` local old-route vertices around
    ///   that point as `grey` (projected to `newOrigin`) and sets `anchor`.
    /// - Case B: no crossing / loop-back -> sets `anchor` to the point on `oldCoords` nearest `deviationOrigin` (for 3.5-4 s visual cue).
    static func classifyReroute(oldCoords: [CLLocationCoordinate2D],
                                newCoords: [CLLocationCoordinate2D],
                                newOrigin: CLLocationCoordinate2D,
                                deviationOrigin: CLLocationCoordinate2D) -> RerouteCase {
        let oldPts = oldCoords.map { project($0, origin: newOrigin) }
        let newPts = newCoords.map { project($0, origin: newOrigin) }
        let devPt = project(deviationOrigin, origin: newOrigin)

        guard oldPts.count >= 2, newPts.count >= 2 else {
            return .branchNewDirection(anchor: (Int(devPt.0.rounded()), Int(devPt.1.rounded())))
        }

        // Nearest point on old route to where deviation started.
        var devOldIdx = 0
        var devOldBest = Double.greatestFiniteMagnitude
        var devAnchor = devPt
        for i in 0..<(oldPts.count - 1) {
            let ax = oldPts[i].0, ay = oldPts[i].1
            let bx = oldPts[i + 1].0, by = oldPts[i + 1].1
            let dx = bx - ax, dy = by - ay
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, ((devPt.0 - ax) * dx + (devPt.1 - ay) * dy) / len2)) : 0
            let qx = ax + dx * t, qy = ay + dy * t
            let d = hypot(devPt.0 - qx, devPt.1 - qy)
            if d < devOldBest {
                devOldBest = d
                devOldIdx = i
                devAnchor = (qx, qy)
            }
        }

        // Walk along newPts (skipping first 35 m right at rider) to find earliest intersection/rejoin with oldPts,
        // or return near devAnchor. Make sure we don't confuse shared destination tail (> 1200 m ahead) with a local rejoin:
        // check the first 1500 m of the new route.
        var walked = 0.0
        var matchOldIdx: Int?
        var matchPoint: (Double, Double)?

        for i in 1..<newPts.count {
            let step = hypot(newPts[i].0 - newPts[i - 1].0, newPts[i].1 - newPts[i - 1].1)
            walked += step
            if walked < 35 { continue }
            if walked > 1500 { break }
            let np = newPts[i]

            if hypot(np.0 - devAnchor.0, np.1 - devAnchor.1) <= 45 {
                matchOldIdx = devOldIdx
                matchPoint = devAnchor
                break
            }

            // Segment intersection or close proximity (<= 22 m) to oldPts.
            for j in 0..<(oldPts.count - 1) {
                if let cross = segmentIntersection(newPts[i - 1], np, oldPts[j], oldPts[j + 1]) {
                    matchOldIdx = j
                    matchPoint = cross
                    break
                }
                let d = segmentDistance(np, oldPts[j], oldPts[j + 1])
                if d <= 22 {
                    matchOldIdx = j
                    matchPoint = np
                    break
                }
            }
            if matchOldIdx != nil { break }
        }

        if let centerIdx = matchOldIdx, let mp = matchPoint {
            // Extract local old-route slice (~250 m before and after centerIdx), simplified to <= 35 vertices.
            var lo = centerIdx
            var backDist = 0.0
            while lo > 0 && backDist < 260 {
                backDist += hypot(oldPts[lo].0 - oldPts[lo - 1].0, oldPts[lo].1 - oldPts[lo - 1].1)
                lo -= 1
            }
            var hi = min(oldPts.count - 1, centerIdx + 1)
            var fwdDist = 0.0
            while hi < oldPts.count - 1 && fwdDist < 260 {
                fwdDist += hypot(oldPts[hi + 1].0 - oldPts[hi].0, oldPts[hi + 1].1 - oldPts[hi].1)
                hi += 1
            }
            let slice = Array(oldPts[lo...hi])
            var tol = 5.0
            var keep = simplifyIndices(slice, tolerance: tol)
            while keep.count > 35 && tol < 120 {
                tol *= 1.5
                keep = simplifyIndices(slice, tolerance: tol)
            }
            let greyInts = keep.prefix(35).map { [Int(slice[$0].0.rounded()), Int(slice[$0].1.rounded())] }
            let anchorInt = (Int(mp.0.rounded()), Int(mp.1.rounded()))
            if greyInts.count >= 2 {
                return .rejoinOldRoute(anchor: anchorInt, grey: greyInts)
            }
        }

        return .branchNewDirection(anchor: (Int(devAnchor.0.rounded()), Int(devAnchor.1.rounded())))
    }

    private static func segmentIntersection(_ a1: (Double, Double), _ a2: (Double, Double),
                                            _ b1: (Double, Double), _ b2: (Double, Double)) -> (Double, Double)? {
        let dax = a2.0 - a1.0, day = a2.1 - a1.1
        let dbx = b2.0 - b1.0, dby = b2.1 - b1.1
        let denom = dax * dby - day * dbx
        guard abs(denom) > 1e-6 else { return nil }
        let ox = b1.0 - a1.0, oy = b1.1 - a1.1
        let t = (ox * dby - oy * dbx) / denom
        let u = (ox * day - oy * dax) / denom
        if t >= 0 && t <= 1 && u >= 0 && u <= 1 {
            return (a1.0 + t * dax, a1.1 + t * day)
        }
        return nil
    }

    /// Clips `features` to a compact sliding window (~320 m radius, biased 80 m ahead along `heading`)
    /// and packs into a single `{"t":"vp","id":N,"r":"...","w":"...","g":"..."}` packet (<= 850 bytes) so the watch
    /// replaces `nav.roads` / `nav.water` / `nav.grey` in-place without accumulating whole-trip geometry in RAM.
    static func viewportMessage(features: MapFeatures, origin: CLLocationCoordinate2D,
                                center: CLLocationCoordinate2D, heading: Double?, routeId: Int,
                                radius: Double = 340, greyZ: String? = nil,
                                nextTurnStreet: String? = nil,
                                roadDetail: Int = 1,
                                includeLabels: Bool = true,
                                showBlocks: Bool = false,
                                showAlerts: Bool = false) -> String? {
        var (cx, cy) = project(center, origin: origin)
        if let heading, heading >= 0 {
            let rad = heading * .pi / 180
            cx += sin(rad) * 80
            cy += cos(rad) * 80
        }
        let effRadius = max(320.0, radius)
        let r2 = effRadius * effRadius
        let minX = cx - effRadius, maxX = cx + effRadius
        let minY = cy - effRadius, maxY = cy + effRadius

        // Fast lat/lon bounding-box pre-filter before projecting roads (avoids projecting far-away roads on long trips).
        let latMargin = (effRadius + 140) / 110_540
        let lonMargin = (effRadius + 140) / max(10_000, cos(center.latitude * .pi / 180) * 111_320)
        let minLat = center.latitude - latMargin, maxLat = center.latitude + latMargin
        let minLon = center.longitude - lonMargin, maxLon = center.longitude + lonMargin

        let minRoadCls = roadDetail == 0 ? 2 : (roadDetail == 1 ? 1 : 0)
        let maxRoadPts = roadDetail == 0 ? 65 : (roadDetail == 1 ? 125 : 220)
        let vpByteBudget = roadDetail >= 2 ? 1450 : maxMessageBytes

        // Single pass: clip nearby roads to circular radius >= 320 m AND collect main + side label candidates.
        var candidates: [(cls: Int, dist: Double, pts: [[Int]])] = []
        var lblCandidates: [(isMain: Bool, prio: Int, dist: Double, len: Double, name: String, a: (Double, Double), b: (Double, Double))] = []
        for road in features.roads where road.points.count >= 2 && road.cls >= minRoadCls {
            var rMinLat = Double.greatestFiniteMagnitude, rMaxLat = -Double.greatestFiniteMagnitude
            var rMinLon = Double.greatestFiniteMagnitude, rMaxLon = -Double.greatestFiniteMagnitude
            for pt in road.points {
                if pt.latitude < rMinLat { rMinLat = pt.latitude }
                if pt.latitude > rMaxLat { rMaxLat = pt.latitude }
                if pt.longitude < rMinLon { rMinLon = pt.longitude }
                if pt.longitude > rMaxLon { rMaxLon = pt.longitude }
            }
            guard rMaxLat >= minLat && rMinLat <= maxLat && rMaxLon >= minLon && rMinLon <= maxLon else { continue }

            let projected = road.points.map { project($0, origin: origin) }
            if includeLabels, let raw = road.name, !raw.isEmpty {
                // Pick the actual straight polyline segment (p0 -> p1) inside the circular viewport closest to rider
                // so the label midpoint sits 100% on the road centerline.
                var bestSeg: (a: (Double, Double), b: (Double, Double), len: Double, dist: Double)?
                for i in 0..<(projected.count - 1) {
                    let p0 = projected[i], p1 = projected[i + 1]
                    let mx = (p0.0 + p1.0) * 0.5, my = (p0.1 + p1.1) * 0.5
                    let dc2 = (mx - cx) * (mx - cx) + (my - cy) * (my - cy)
                    guard dc2 <= r2 else { continue }
                    let segLen = hypot(p1.0 - p0.0, p1.1 - p0.1)
                    guard segLen >= 16.0 else { continue }
                    let dc = dc2.squareRoot()
                    if let cur = bestSeg {
                        if dc < cur.dist - 15 || (abs(dc - cur.dist) <= 15 && segLen > cur.len) {
                            bestSeg = (p0, p1, segLen, dc)
                        }
                    } else {
                        bestSeg = (p0, p1, segLen, dc)
                    }
                }
                if let seg = bestSeg {
                    let clean = Self.vietnameseStreetLabel(raw)
                    if !clean.isEmpty {
                        let isTurnRoad = nextTurnStreet.map { !$0.isEmpty && raw.localizedCaseInsensitiveContains($0) } ?? false
                        let isCurrentRoad = seg.dist <= 38.0
                        let prio = (isTurnRoad ? 12 : 0) + road.cls * 2
                        lblCandidates.append((isCurrentRoad, prio, seg.dist, seg.len, clean, seg.a, seg.b))
                    }
                }
            }
            var current: [(Double, Double)] = []
            func flush() {
                guard current.count >= 2 else { current.removeAll(keepingCapacity: true); return }
                let idx = simplifyIndices(current, tolerance: 6)
                guard idx.count >= 2 else { current.removeAll(keepingCapacity: true); return }
                let simplified = idx.map { current[$0] }
                var best = Double.greatestFiniteMagnitude
                for p in simplified { best = min(best, hypot(p.0 - cx, p.1 - cy)) }
                let ints = simplified.prefix(24).map { [Int($0.0.rounded()), Int($0.1.rounded())] }
                if ints.count >= 2 {
                    candidates.append((min(3, max(0, road.cls)), best - Double(road.cls) * 60, ints))
                }
                current.removeAll(keepingCapacity: true)
            }
            for i in 0..<projected.count {
                let p = projected[i]
                let inside = (p.0 - cx) * (p.0 - cx) + (p.1 - cy) * (p.1 - cy) <= r2
                if inside {
                    if current.isEmpty, i > 0 { current.append(projected[i - 1]) }
                    current.append(p)
                } else if !current.isEmpty {
                    current.append(p)
                    flush()
                }
            }
            flush()
        }
        candidates.sort { $0.dist < $1.dist }

        // Clip water polygons only at Full detail (roadDetail == 2) to keep Fit 3/4 ultra-light.
        var waterZ = ""
        if roadDetail >= 2 {
            let boxCorners = [(minX, minY), (maxX, maxY)]
            let clippedWater = water(features.water, origin: origin, around: boxCorners, margin: 0, maxPoints: 70)
            if let firstWater = encodeWater(clippedWater, routeId: routeId).first,
               let zRange = firstWater.range(of: "\"z\":\""),
               let endQuote = firstWater[zRange.upperBound...].firstIndex(of: "\"") {
                let candidateZ = String(firstWater[zRange.upperBound..<endQuote])
                if candidateZ.count <= 220 { waterZ = candidateZ }
            }
        }

        // Hard label quota: 1 slot for main/current road + up to 3 distinct side/intersecting roads (5 on GT Full).
        var lblItems: [String] = []
        if includeLabels {
            var seenNames = Set<String>()
            let mainLimit = 1
            let sideLimit = roadDetail >= 2 ? 5 : 3
            var mainCount = 0
            var sideCount = 0
            let mainPool = lblCandidates.filter { $0.isMain }.sorted { $0.dist < $1.dist }
            for item in mainPool {
                guard mainCount < mainLimit else { break }
                guard seenNames.insert(item.name).inserted else { continue }
                let x1 = Int(item.a.0.rounded()), y1 = Int(item.a.1.rounded())
                let x2 = Int(item.b.0.rounded()), y2 = Int(item.b.1.rounded())
                lblItems.append("[\(x1),\(y1),\(x2),\(y2),\(json(item.name)),1]")
                mainCount += 1
            }
            let sidePool = lblCandidates.filter { !$0.isMain }.sorted {
                if $0.prio != $1.prio { return $0.prio > $1.prio }
                return $0.dist < $1.dist
            }
            for item in sidePool {
                guard sideCount < sideLimit else { break }
                guard seenNames.insert(item.name).inserted else { continue }
                let x1 = Int(item.a.0.rounded()), y1 = Int(item.a.1.rounded())
                let x2 = Int(item.b.0.rounded()), y2 = Int(item.b.1.rounded())
                lblItems.append("[\(x1),\(y1),\(x2),\(y2),\(json(item.name)),0]")
                sideCount += 1
            }
        }
        let lblExtra = includeLabels
            ? (lblItems.isEmpty ? "" : ",\"lbl\":[\(lblItems.joined(separator: ","))]")
            : ",\"lbl\":[]"

        // GT-only optional 2D flat green/block polygons & alert markers (never sent on Light/Medium).
        var gtExtra = ""
        if roadDetail >= 2 && showBlocks && !features.green.isEmpty {
            let boxCorners = [(minX, minY), (maxX, maxY)]
            let clipped = water(features.green, origin: origin, around: boxCorners, margin: 0, maxPoints: 48)
            if !clipped.isEmpty {
                let polys = clipped.prefix(8).map { ring in
                    "[" + ring.flatMap { [$0[0], $0[1]] }.map(String.init).joined(separator: ",") + "]"
                }
                gtExtra += ",\"blk\":[\(polys.joined(separator: ","))]"
            }
        }
        if roadDetail >= 2 && showAlerts && !features.places.isEmpty {
            let alerts = features.places.compactMap { pl -> (Double, Int, Int, Int)? in
                let p = project(pl.location, origin: origin)
                let d = hypot(p.0 - cx, p.1 - cy)
                guard d <= min(effRadius, 500.0) else { return nil }
                let kind = pl.kind == "f" || pl.kind == "h" ? 2 : 1
                return (d, Int(p.0.rounded()), Int(p.1.rounded()), kind)
            }.sorted { $0.0 < $1.0 }.prefix(2)
            if !alerts.isEmpty {
                let list = alerts.map { "[\($0.1),\($0.2),\($0.3),\(Int($0.0.rounded()))]" }.joined(separator: ",")
                gtExtra += ",\"poi\":[\(list)]"
            }
        }

        let greyExtra = greyZ.map { ",\"g\":\"\($0)\"" } ?? ""
        let roadCharBudget = max(0, vpByteBudget - 64 - waterZ.count - greyExtra.count - lblExtra.count - gtExtra.count)
        var roadZ = ""
        var prev = (0, 0)
        var usedPoints = 0
        for item in candidates where usedPoints < maxRoadPts {
            var piece = encodeInt(item.cls) + encodeInt(item.pts.count)
            var p = prev
            for pt in item.pts {
                piece += encodeInt(pt[0] - p.0) + encodeInt(pt[1] - p.1)
                p = (pt[0], pt[1])
            }
            if roadZ.count + piece.count > roadCharBudget { break }
            roadZ += piece
            prev = p
            usedPoints += item.pts.count
        }
        guard !roadZ.isEmpty || !waterZ.isEmpty || greyZ != nil || !lblExtra.isEmpty || !gtExtra.isEmpty else { return nil }
        var out = "{\"t\":\"vp\",\"id\":\(routeId)"
        if !roadZ.isEmpty { out += ",\"r\":\"\(roadZ)\"" }
        if !waterZ.isEmpty { out += ",\"w\":\"\(waterZ)\"" }
        if let greyZ { out += ",\"g\":\"\(greyZ)\"" }
        if !lblExtra.isEmpty { out += lblExtra }
        if !gtExtra.isEmpty { out += gtExtra }
        out += "}"
        return out
    }

    /// Lightweight `vp` update that only sets or clears the Case A old-route grey overlay.
    static func greyOverlayMessage(greyZ: String, routeId: Int) -> String {
        "{\"t\":\"vp\",\"id\":\(routeId),\"g\":\"\(greyZ)\"}"
    }

    /// Trims to `maxChars` without chopping the last letter off the final word.
    static func trimWholeWords(_ raw: String, maxChars: Int) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count > maxChars else { return s }
        let cut = String(s.prefix(maxChars))
        if let space = cut.lastIndex(of: " "), space > cut.startIndex {
            return String(cut[..<space]).trimmingCharacters(in: .whitespaces)
        }
        return cut.trimmingCharacters(in: .whitespaces)
    }

    /// Keeps clean Vietnamese diacritics (`à, á, ệ, ơ, ư, đ...`), strips only redundant prefixes,
    /// and trims at whole-word boundary (<= 22 chars) so long names never lose their final letter.
    static func vietnameseStreetLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Đường ", "Phố ", "Đại lộ ", "Quốc lộ ", "Ngõ ", "Hẻm ", "Kiệt ", "Duong ", "Pho ", "Dai lo "] {
            if s.lowercased().hasPrefix(prefix.lowercased()) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        return trimWholeWords(s, maxChars: 22)
    }

    /// Strips Vietnamese prefixes/diacritics to clean uppercase ASCII (<= 22 chars, never chopping mid-word).
    static func asciiStreetLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Đường ", "Phố ", "Đại lộ ", "Quốc lộ ", "Ngõ ", "Hẻm ", "Kiệt ", "Duong ", "Pho ", "Dai lo "] {
            if s.lowercased().hasPrefix(prefix.lowercased()) {
                s = String(s.dropFirst(prefix.count))
                break
            }
        }
        s = s.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
        s = s.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let allowed = s.uppercased().filter { ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") || $0 == " " }
        return trimWholeWords(allowed, maxChars: 22)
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
    static func encodeWater(_ rings: [[[Int]]], routeId: Int, kind: String = "water") -> [String] {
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
            messages.append("{\"t\":\"\(kind)\",\"id\":\(routeId),\"k\":\(messages.count),\"z\":\"\(z)\"}")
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
