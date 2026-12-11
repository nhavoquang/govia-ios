import Compression
import CoreLocation
import Foundation

struct RoadLine {
    /// 0 service/minor, 1 residential, 2 secondary/tertiary, 3 primary/trunk/motorway.
    var cls: Int
    var name: String?
    var points: [CLLocationCoordinate2D]
    /// Speed limit in km/h from the OSM `maxspeed` tag, when it is a plain number.
    var maxspeed: Int? = nil
    var major: Bool { cls >= 2 }
}

/// A river or lake outline (closed ring).
struct WaterArea {
    var points: [CLLocationCoordinate2D]
}

/// A named point drawn as a small label: an area name (phường, khu) or a landmark.
struct MapPlace {
    /// "a" area, "h" hospital, "f" fuel, "s" school, "m" market, "p" park, "l" landmark.
    var kind: String
    var name: String
    var location: CLLocationCoordinate2D
}

/// Traffic light or speed camera point along the route (from OSM Overpass).
struct MapSignal: Equatable {
    enum Kind: String {
        case trafficLight
        case speedCamera
    }
    var kind: Kind
    var name: String
    var location: CLLocationCoordinate2D

    static func == (a: MapSignal, b: MapSignal) -> Bool {
        a.kind == b.kind && a.name == b.name &&
            a.location.latitude == b.location.latitude && a.location.longitude == b.location.longitude
    }
}

struct MapFeatures {
    var roads: [RoadLine] = []
    var water: [WaterArea] = []
    /// Parks, grass and woods (closed rings).
    var green: [WaterArea] = []
    var places: [MapPlace] = []
    var signals: [MapSignal] = []
}

/// Caches the OpenFreeMap vector tile URL template across requests.
private actor TileTemplateCache {
    static let shared = TileTemplateCache()
    private var cachedTemplate: String?
    private static let key = "map.tileTemplate", dateKey = "map.tileTemplateAt"

    func template() async -> String? {
        if let cachedTemplate { return cachedTemplate }
        // Asking for it costs a round trip before the first street; it changes about once a week.
        let saved = UserDefaults.standard.string(forKey: Self.key)
        if let saved, Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: Self.dateKey) < 86_400 {
            cachedTemplate = saved
            return saved
        }
        guard let url = URL(string: "https://tiles.openfreemap.org/planet") else { return nil }
        var request = URLRequest(url: url)
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 6
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tiles = json["tiles"] as? [String],
              let first = tiles.first
        else { return saved }
        cachedTemplate = first
        UserDefaults.standard.set(first, forKey: Self.key)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.dateKey)
        return first
    }
}

/// Fetches the roads, water, parks and landmarks around a route for the watch vector map.
/// Primary source: OpenFreeMap zoom-14 Mapbox Vector Tiles (fast CDN, same data as the iPhone map).
/// Fallback: OpenStreetMap Overpass API mirrors. Data © OpenStreetMap contributors, ODbL.
struct RoadsService {
    /// Public Overpass servers, tried in turn: each is rate limited and may answer 429/504 when busy.
    var endpoints = [URL(string: "https://overpass-api.de/api/interpreter")!,
                     URL(string: "https://overpass.private.coffee/api/interpreter")!,
                     URL(string: "https://overpass.kumi.systems/api/interpreter")!]

    static func roadClass(_ highway: String) -> Int {
        switch highway {
        case "motorway", "trunk", "primary", "motorway_link", "trunk_link", "primary_link": return 3
        case "secondary", "tertiary", "secondary_link", "tertiary_link": return 2
        case "residential", "unclassified", "living_street", "minor", "street", "street_limited": return 1
        default: return 0
        }
    }

    static func tileRoadClass(_ cls: String) -> Int? {
        switch cls {
        case "motorway", "trunk", "primary": return 3
        case "secondary", "tertiary": return 2
        case "minor", "street", "street_limited", "residential", "unclassified", "living_street": return 1
        case "service": return 0
        default: return nil
        }
    }

    /// Roads within `radius` metres of the route line, plus rivers, parks and places near it.
    func features(along route: [CLLocationCoordinate2D], radius: Int = 80) async throws -> MapFeatures {
        guard !route.isEmpty else { return MapFeatures() }
        if let fast = await vectorTileFeatures(along: route, roadRadius: Double(max(radius, 100))),
           !fast.roads.isEmpty {
            return fast
        }
        return try await overpassFeatures(along: route, radius: radius)
    }

    // MARK: OpenFreeMap Vector Tiles (MVT z14)

    /// Every road, river and park in a square around `center`, for the watch's map pictures. Decoded z14 tiles
    /// (about 2.4 km wide) are kept in memory, so neighbouring pictures need no new download.
    /// nil when part of the area could not be loaded (never a half-empty map).
    static func areaFeatures(center: CLLocationCoordinate2D, halfMeters: Double) async -> MapFeatures? {
        let area = await areaFeatures(center: center, halfMeters: halfMeters, wait: 15)
        return area.complete ? area.map : nil
    }

    /// What is at hand after `wait` seconds at most, and whether that is everything. Tiles still on their way go on
    /// loading for the next picture.
    static func areaFeatures(center: CLLocationCoordinate2D, halfMeters: Double,
                             wait: Double) async -> (map: MapFeatures, complete: Bool) {
        let tiles = tilesAlong([center], marginMeters: halfMeters, zoom: 14, maxTiles: 4)
        for tile in tiles { Task { _ = await TileStore.shared.tile(tile) } }
        let deadline = Date().addingTimeInterval(wait)
        var ready = await TileStore.shared.decoded(tiles)
        while ready.count < tiles.count, Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000)
            ready = await TileStore.shared.decoded(tiles)
        }
        var out = MapFeatures()
        for t in ready {
            out.roads += t.unnamedRoads + t.namedRoads
            out.water += t.water
            out.green += t.green
        }
        return (map: out, complete: ready.count == tiles.count)
    }

    /// z14 map tiles, shared by the route's map detail and the watch's pictures, so a picture along the route needs no
    /// download of its own. Each tile is downloaded once, however many ask for it.
    private actor TileStore {
        static let shared = TileStore()
        private var raw: [TileCoord: Data] = [:]
        private var rawOrder: [TileCoord] = []
        private var loading: [TileCoord: Task<Data?, Never>] = [:]
        private var tiles: [TileCoord: TileDecoded] = [:]
        private var order: [TileCoord] = []

        func data(_ c: TileCoord) async -> Data? {
            if let d = raw[c] { return d }
            if let running = loading[c] { return await running.value }
            let task = Task { await Self.download(c) }
            loading[c] = task
            let d = await task.value
            loading[c] = nil
            if let d, raw[c] == nil {
                raw[c] = d
                rawOrder.append(c)
                // About 0.4 MB each in a city.
                if rawOrder.count > 24 { raw[rawOrder.removeFirst()] = nil }
            }
            return d
        }

        func tile(_ c: TileCoord) async -> TileDecoded? {
            if let t = tiles[c] { return t }
            guard let d = await data(c) else { return nil }
            if let t = tiles[c] { return t }
            let t = RoadsService.decodeMVTTile(d, zoom: 14, tx: c.x, ty: c.y)
            tiles[c] = t
            order.append(c)
            if order.count > 9 { tiles[order.removeFirst()] = nil }
            return t
        }

        /// Those of `wanted` that are ready to use.
        func decoded(_ wanted: [TileCoord]) -> [TileDecoded] { wanted.compactMap { tiles[$0] } }

        /// A connection can hang without an error: after 2.5 s the tile is asked for again over a new one.
        private static func download(_ c: TileCoord) async -> Data? {
            guard let template = await TileTemplateCache.shared.template(),
                  let url = URL(string: template
                    .replacingOccurrences(of: "{z}", with: "14")
                    .replacingOccurrences(of: "{x}", with: "\(c.x)")
                    .replacingOccurrences(of: "{y}", with: "\(c.y)")) else { return nil }
            return await withTaskGroup(of: Data?.self) { group -> Data? in
                group.addTask { await fetch(url, session) }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    return Task.isCancelled ? nil : await fetch(url, spare)
                }
                for await d in group {
                    if let d { group.cancelAll(); return d }
                }
                return nil
            }
        }

        private static let session = limited(), spare = limited()
        private static func limited() -> URLSession {
            let c = URLSessionConfiguration.default
            c.timeoutIntervalForRequest = 7
            c.timeoutIntervalForResource = 14
            return URLSession(configuration: c)
        }

        private static func fetch(_ url: URL, _ session: URLSession) async -> Data? {
            var req = URLRequest(url: url)
            req.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
            return RoadsService.gunzipIfNeeded(data)
        }
    }

    private struct TileCoord: Hashable {
        let x: Int
        let y: Int
    }

    private func vectorTileFeatures(along route: [CLLocationCoordinate2D], roadRadius: Double) async -> MapFeatures? {
        guard let origin = route.first else { return nil }
        let zoom = 14
        let tiles = Self.tilesAlong(route, marginMeters: 350, zoom: zoom, maxTiles: 14)
        guard !tiles.isEmpty else { return nil }

        let thinned = Self.thin(route, maxPoints: 200)
        let cosLat = cos(origin.latitude * .pi / 180.0)
        func toMeters(_ c: CLLocationCoordinate2D) -> (Double, Double) {
            ((c.longitude - origin.longitude) * cosLat * 111_320.0,
             (c.latitude - origin.latitude) * 110_540.0)
        }
        let routeM = thinned.map(toMeters)
        var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
        for p in routeM {
            minX = min(minX, p.0); maxX = max(maxX, p.0)
            minY = min(minY, p.1); maxY = max(maxY, p.1)
        }

        let fetched = await withTaskGroup(of: (TileCoord, Data)?.self) { group -> [(TileCoord, Data)] in
            for tile in tiles {
                group.addTask {
                    guard let d = await TileStore.shared.data(tile) else { return nil }
                    return (tile, d)
                }
            }
            var list: [(TileCoord, Data)] = []
            for await item in group {
                if let item { list.append(item) }
            }
            return list
        }
        guard !fetched.isEmpty else { return nil }

        func distToRoute(_ p: (Double, Double)) -> Double {
            guard routeM.count >= 2 else {
                return routeM.first.map { hypot(p.0 - $0.0, p.1 - $0.1) } ?? .greatestFiniteMagnitude
            }
            var best = Double.greatestFiniteMagnitude
            for i in 1..<routeM.count {
                let d = Self.segDist(p, routeM[i - 1], routeM[i])
                if d < best { best = d }
            }
            return best
        }

        func lineNearRoute(_ pts: [(Double, Double)], within limit: Double) -> Bool {
            var pMinX = Double.greatestFiniteMagnitude, pMaxX = -Double.greatestFiniteMagnitude
            var pMinY = Double.greatestFiniteMagnitude, pMaxY = -Double.greatestFiniteMagnitude
            for p in pts {
                pMinX = min(pMinX, p.0); pMaxX = max(pMaxX, p.0)
                pMinY = min(pMinY, p.1); pMaxY = max(pMaxY, p.1)
            }
            if pMaxX < minX - limit || pMinX > maxX + limit || pMaxY < minY - limit || pMinY > maxY + limit {
                return false
            }
            for p in pts where distToRoute(p) <= limit { return true }
            if pts.count >= 2 {
                let mid = ((pts[0].0 + pts[pts.count - 1].0) * 0.5, (pts[0].1 + pts[pts.count - 1].1) * 0.5)
                if distToRoute(mid) <= limit { return true }
            }
            return false
        }

        var namedRoads: [(RoadLine, [(Double, Double)])] = []
        var unnamedCandidates: [(RoadLine, [(Double, Double)])] = []
        var out = MapFeatures()
        var seenPlaces = Set<String>()

        for (tile, raw) in fetched {
            let parsed = Self.decodeMVTTile(raw, zoom: zoom, tx: tile.x, ty: tile.y)
            for r in parsed.namedRoads {
                let m = r.points.map(toMeters)
                if lineNearRoute(m, within: roadRadius) {
                    namedRoads.append((r, m))
                }
            }
            for r in parsed.unnamedRoads {
                let m = r.points.map(toMeters)
                if lineNearRoute(m, within: roadRadius) {
                    unnamedCandidates.append((r, m))
                }
            }
            for w in parsed.water {
                let m = w.points.map(toMeters)
                if m.contains(where: { $0.0 >= minX - 450 && $0.0 <= maxX + 450 && $0.1 >= minY - 450 && $0.1 <= maxY + 450 }) {
                    out.water.append(w)
                }
            }
            for g in parsed.green {
                let m = g.points.map(toMeters)
                if m.contains(where: { $0.0 >= minX - 280 && $0.0 <= maxX + 280 && $0.1 >= minY - 280 && $0.1 <= maxY + 280 }) {
                    out.green.append(g)
                }
            }
            for p in parsed.places {
                let key = p.kind + ":" + p.name
                guard seenPlaces.insert(key).inserted else { continue }
                let m = toMeters(p.location)
                if distToRoute(m) <= (p.kind == "a" ? 650 : 220) {
                    out.places.append(p)
                }
            }
        }

        // Keep named road geometries first, then add unnamed segments from `transportation`
        // that are not duplicates of an already-kept `transportation_name` stretch.
        out.roads.reserveCapacity(namedRoads.count + unnamedCandidates.count)
        for (road, _) in namedRoads {
            out.roads.append(road)
        }
        for (road, m) in unnamedCandidates {
            let mid = m[m.count / 2]
            var covered = false
            for (_, nm) in namedRoads where nm.count >= 2 {
                for j in 1..<nm.count where Self.segDist(mid, nm[j - 1], nm[j]) < 7.0 {
                    covered = true
                    break
                }
                if covered { break }
            }
            if !covered {
                out.roads.append(road)
            }
        }
        return out
    }

    private static func segDist(_ p: (Double, Double), _ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let dx = b.0 - a.0, dy = b.1 - a.1
        let len2 = dx * dx + dy * dy
        var t = len2 > 0 ? ((p.0 - a.0) * dx + (p.1 - a.1) * dy) / len2 : 0
        t = max(0, min(1, t))
        return hypot(p.0 - (a.0 + t * dx), p.1 - (a.1 + t * dy))
    }

    private static func tilesAlong(_ route: [CLLocationCoordinate2D], marginMeters: Double, zoom: Int, maxTiles: Int) -> [TileCoord] {
        let sample = thin(route, maxPoints: 120)
        let n = Double(1 << zoom)
        let maxIdx = (1 << zoom) - 1
        var seen = Set<TileCoord>()
        var ordered: [TileCoord] = []
        func tileFor(lat: Double, lon: Double) -> TileCoord {
            let clampedLat = max(-85.05, min(85.05, lat))
            let rad = clampedLat * .pi / 180.0
            let tx = max(0, min(maxIdx, Int(floor((lon + 180.0) / 360.0 * n))))
            let ty = max(0, min(maxIdx, Int(floor((1.0 - log(tan(rad) + 1.0 / cos(rad)) / .pi) / 2.0 * n))))
            return TileCoord(x: tx, y: ty)
        }
        for c in sample {
            let dLat = marginMeters / 110_540.0
            let dLon = marginMeters / max(10_000.0, cos(c.latitude * .pi / 180.0) * 111_320.0)
            for (la, lo) in [(c.latitude, c.longitude),
                             (c.latitude - dLat, c.longitude - dLon),
                             (c.latitude - dLat, c.longitude + dLon),
                             (c.latitude + dLat, c.longitude - dLon),
                             (c.latitude + dLat, c.longitude + dLon)] {
                let t = tileFor(lat: la, lon: lo)
                if seen.insert(t).inserted {
                    ordered.append(t)
                    if ordered.count >= maxTiles { return ordered }
                }
            }
        }
        return ordered
    }

    private static func gunzipIfNeeded(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return data }
        let flags = bytes[3]
        var header = 10
        if (flags & 0x04) != 0 {
            guard header + 2 <= bytes.count else { return data }
            let xlen = Int(bytes[header]) | (Int(bytes[header + 1]) << 8)
            header += 2 + xlen
        }
        if (flags & 0x08) != 0 {
            while header < bytes.count && bytes[header] != 0 { header += 1 }
            header += 1
        }
        if (flags & 0x10) != 0 {
            while header < bytes.count && bytes[header] != 0 { header += 1 }
            header += 1
        }
        if (flags & 0x02) != 0 { header += 2 }
        guard header < bytes.count - 8 else { return data }
        let bodyCount = bytes.count - 8 - header
        var cap = max(bodyCount * 4, 65_536)
        while cap <= 8_388_608 {
            var dst = [UInt8](repeating: 0, count: cap)
            let written = bytes.withUnsafeBufferPointer { srcBuf -> Int in
                guard let base = srcBuf.baseAddress else { return 0 }
                return compression_decode_buffer(&dst, cap, base.advanced(by: header), bodyCount, nil, COMPRESSION_ZLIB)
            }
            if written > 0 && written < cap {
                return Data(dst.prefix(written))
            }
            cap *= 2
        }
        return data
    }

    private struct TileDecoded {
        var namedRoads: [RoadLine] = []
        var unnamedRoads: [RoadLine] = []
        var water: [WaterArea] = []
        var green: [WaterArea] = []
        var places: [MapPlace] = []
    }

    private static func decodeMVTTile(_ data: Data, zoom: Int, tx: Int, ty: Int) -> TileDecoded {
        let bytes = [UInt8](data)
        var out = TileDecoded()
        let n = Double(1 << zoom)
        func toCoord(_ px: Int, _ py: Int, _ extent: Double) -> CLLocationCoordinate2D {
            let lon = (Double(tx) + Double(px) / extent) / n * 360.0 - 180.0
            let yNorm = .pi * (1.0 - 2.0 * (Double(ty) + Double(py) / extent) / n)
            let lat = atan(sinh(yNorm)) * 180.0 / .pi
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }

        var i = 0
        while i < bytes.count {
            guard let tag = readVarint(bytes, &i) else { break }
            let wire = Int(tag & 7)
            let field = Int(tag >> 3)
            if field == 3 && wire == 2 {
                guard let len = readVarint(bytes, &i), i + Int(len) <= bytes.count else { break }
                let layerEnd = i + Int(len)
                parseLayer(bytes, from: i, to: layerEnd, toCoord: toCoord, into: &out)
                i = layerEnd
            } else if !skipField(bytes, &i, wire: wire) {
                break
            }
        }
        return out
    }

    private static func parseLayer(_ bytes: [UInt8], from start: Int, to end: Int,
                                   toCoord: (Int, Int, Double) -> CLLocationCoordinate2D,
                                   into out: inout TileDecoded) {
        var j = start
        var layerName = ""
        var extent = 4096.0
        var keys: [String] = []
        var values: [String] = []
        var featureRanges: [(Int, Int)] = []

        while j < end {
            guard let tag = readVarint(bytes, &j) else { return }
            let wire = Int(tag & 7)
            let field = Int(tag >> 3)
            if wire == 0 {
                guard let v = readVarint(bytes, &j) else { return }
                if field == 5 && v > 0 { extent = Double(v) }
            } else if wire == 2 {
                guard let len = readVarint(bytes, &j), j + Int(len) <= end else { return }
                let subStart = j
                let subEnd = j + Int(len)
                j = subEnd
                switch field {
                case 1:
                    layerName = String(decoding: bytes[subStart..<subEnd], as: UTF8.self)
                    if !["transportation", "transportation_name", "water", "landuse", "landcover", "place", "poi"].contains(layerName) && subStart > start {
                        // Layer name usually comes first; if not needed, bail out quickly when already known.
                        return
                    }
                case 2:
                    featureRanges.append((subStart, subEnd))
                case 3:
                    keys.append(String(decoding: bytes[subStart..<subEnd], as: UTF8.self))
                case 4:
                    values.append(parseValue(bytes, from: subStart, to: subEnd))
                default:
                    break
                }
            } else if !skipField(bytes, &j, wire: wire) {
                return
            }
        }

        guard ["transportation", "transportation_name", "water", "landuse", "landcover", "place", "poi"].contains(layerName) else { return }

        for (fStart, fEnd) in featureRanges {
            var k = fStart
            var gType = 0
            var tagPairs: [Int] = []
            var geomCmds: [UInt64] = []
            while k < fEnd {
                guard let fTag = readVarint(bytes, &k) else { break }
                let fw = Int(fTag & 7)
                let ff = Int(fTag >> 3)
                if fw == 0 {
                    guard let fv = readVarint(bytes, &k) else { break }
                    if ff == 3 { gType = Int(fv) }
                } else if fw == 2 {
                    guard let fl = readVarint(bytes, &k), k + Int(fl) <= fEnd else { break }
                    let pEnd = k + Int(fl)
                    if ff == 2 {
                        while k < pEnd, let tv = readVarint(bytes, &k) { tagPairs.append(Int(tv)) }
                        k = pEnd
                    } else if ff == 4 {
                        while k < pEnd, let gv = readVarint(bytes, &k) { geomCmds.append(gv) }
                        k = pEnd
                    } else {
                        k = pEnd
                    }
                } else if !skipField(bytes, &k, wire: fw) {
                    break
                }
            }

            var tags: [String: String] = [:]
            var ti = 0
            while ti + 1 < tagPairs.count {
                let ki = tagPairs[ti], vi = tagPairs[ti + 1]
                if ki >= 0 && ki < keys.count && vi >= 0 && vi < values.count {
                    tags[keys[ki]] = values[vi]
                }
                ti += 2
            }

            switch layerName {
            case "transportation_name":
                guard gType == 2, let cls = tileRoadClass(tags["class"] ?? "") else { continue }
                let name = (tags["name:vi"] ?? tags["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                for line in decodeLines(geomCmds) where line.count >= 2 {
                    out.namedRoads.append(RoadLine(cls: cls, name: name, points: line.map { toCoord($0.0, $0.1, extent) }))
                }
            case "transportation":
                guard gType == 2, let cls = tileRoadClass(tags["class"] ?? "") else { continue }
                if tags["brunnel"] == "tunnel" && cls == 0 { continue }
                let rawName = (tags["name:vi"] ?? tags["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                for line in decodeLines(geomCmds) where line.count >= 2 {
                    let coords = line.map { toCoord($0.0, $0.1, extent) }
                    if !rawName.isEmpty {
                        out.namedRoads.append(RoadLine(cls: cls, name: rawName, points: coords))
                    } else {
                        out.unnamedRoads.append(RoadLine(cls: cls, name: nil, points: coords))
                    }
                }
            case "water":
                guard gType == 3 else { continue }
                for ring in decodeExteriorRings(geomCmds) where ring.count >= 3 {
                    out.water.append(WaterArea(points: ring.map { toCoord($0.0, $0.1, extent) }))
                }
            case "landuse", "landcover":
                guard gType == 3 else { continue }
                let cls = tags["class"] ?? ""
                guard ["park", "garden", "pitch", "grass", "wood", "forest", "cemetery", "stadium", "playground"].contains(cls) else { continue }
                for ring in decodeExteriorRings(geomCmds) where ring.count >= 3 {
                    out.green.append(WaterArea(points: ring.map { toCoord($0.0, $0.1, extent) }))
                }
            case "place":
                guard gType == 1 else { continue }
                let cls = tags["class"] ?? ""
                guard ["suburb", "quarter", "neighbourhood"].contains(cls) else { continue }
                let name = (tags["name:vi"] ?? tags["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, let pt = decodeFirstPoint(geomCmds) else { continue }
                out.places.append(MapPlace(kind: "a", name: name, location: toCoord(pt.0, pt.1, extent)))
            case "poi":
                guard gType == 1 else { continue }
                let cls = tags["class"] ?? ""
                let kind: String?
                switch cls {
                case "hospital": kind = "h"
                case "fuel": kind = "f"
                case "school", "college": kind = "s"
                case "grocery", "marketplace": kind = "m"
                case "park", "garden": kind = "p"
                case "attraction", "museum": kind = "l"
                default: kind = nil
                }
                guard let kind else { continue }
                let name = (tags["name:vi"] ?? tags["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, let pt = decodeFirstPoint(geomCmds) else { continue }
                out.places.append(MapPlace(kind: kind, name: name, location: toCoord(pt.0, pt.1, extent)))
            default:
                break
            }
        }
    }

    private static func parseValue(_ bytes: [UInt8], from start: Int, to end: Int) -> String {
        var k = start
        while k < end {
            guard let tag = readVarint(bytes, &k) else { break }
            let w = Int(tag & 7)
            let f = Int(tag >> 3)
            if w == 2 {
                guard let len = readVarint(bytes, &k), k + Int(len) <= end else { break }
                let s = String(decoding: bytes[k..<(k + Int(len))], as: UTF8.self)
                k += Int(len)
                if f == 1 { return s }
            } else if w == 0 {
                guard let v = readVarint(bytes, &k) else { break }
                if f == 4 || f == 5 { return "\(v)" }
            } else if !skipField(bytes, &k, wire: w) {
                break
            }
        }
        return ""
    }

    private static func decodeFirstPoint(_ cmds: [UInt64]) -> (Int, Int)? {
        guard cmds.count >= 3 else { return nil }
        let cmd = Int(cmds[0] & 7)
        let count = Int(cmds[0] >> 3)
        guard cmd == 1 && count >= 1 else { return nil }
        return (unzigzag(cmds[1]), unzigzag(cmds[2]))
    }

    private static func decodeLines(_ cmds: [UInt64]) -> [[(Int, Int)]] {
        var lines: [[(Int, Int)]] = []
        var cur: [(Int, Int)] = []
        var x = 0, y = 0, i = 0
        while i < cmds.count {
            let hdr = cmds[i]; i += 1
            let cmd = Int(hdr & 7)
            let count = Int(hdr >> 3)
            if cmd == 1 {
                if cur.count >= 2 { lines.append(cur) }
                cur = []
                for _ in 0..<count {
                    guard i + 1 < cmds.count else { return lines }
                    x += unzigzag(cmds[i]); y += unzigzag(cmds[i + 1]); i += 2
                    cur = [(x, y)]
                }
            } else if cmd == 2 {
                for _ in 0..<count {
                    guard i + 1 < cmds.count else { break }
                    x += unzigzag(cmds[i]); y += unzigzag(cmds[i + 1]); i += 2
                    cur.append((x, y))
                }
            } else if cmd == 7 {
                if cur.count >= 2, let first = cur.first { cur.append(first) }
            } else {
                break
            }
        }
        if cur.count >= 2 { lines.append(cur) }
        return lines
    }

    /// MVT 2.1 polygons: exterior rings wind clockwise in screen coords (positive shoelace sum x1*y2 - x2*y1).
    private static func decodeExteriorRings(_ cmds: [UInt64]) -> [[(Int, Int)]] {
        var rings: [[(Int, Int)]] = []
        var cur: [(Int, Int)] = []
        var x = 0, y = 0, i = 0
        func flush() {
            guard cur.count >= 3 else { cur = []; return }
            var area: Int64 = 0
            for idx in 0..<cur.count {
                let a = cur[idx], b = cur[(idx + 1) % cur.count]
                area += Int64(a.0) * Int64(b.1) - Int64(b.0) * Int64(a.1)
            }
            if area > 0 { rings.append(cur) }
            cur = []
        }
        while i < cmds.count {
            let hdr = cmds[i]; i += 1
            let cmd = Int(hdr & 7)
            let count = Int(hdr >> 3)
            if cmd == 1 {
                flush()
                for _ in 0..<count {
                    guard i + 1 < cmds.count else { return rings }
                    x += unzigzag(cmds[i]); y += unzigzag(cmds[i + 1]); i += 2
                    cur = [(x, y)]
                }
            } else if cmd == 2 {
                for _ in 0..<count {
                    guard i + 1 < cmds.count else { break }
                    x += unzigzag(cmds[i]); y += unzigzag(cmds[i + 1]); i += 2
                    cur.append((x, y))
                }
            } else if cmd == 7 {
                flush()
            } else {
                break
            }
        }
        flush()
        return rings
    }

    private static func readVarint(_ bytes: [UInt8], _ index: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count && shift < 64 {
            let b = bytes[index]
            index += 1
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 { return result }
            shift += 7
        }
        return nil
    }

    private static func unzigzag(_ n: UInt64) -> Int {
        let v = UInt32(truncatingIfNeeded: n)
        return Int(Int32(bitPattern: (v >> 1) ^ (0 &- (v & 1))))
    }

    private static func skipField(_ bytes: [UInt8], _ index: inout Int, wire: Int) -> Bool {
        switch wire {
        case 0:
            return readVarint(bytes, &index) != nil
        case 1:
            guard index + 8 <= bytes.count else { return false }
            index += 8
            return true
        case 2:
            guard let len = readVarint(bytes, &index), index + Int(len) <= bytes.count else { return false }
            index += Int(len)
            return true
        case 5:
            guard index + 4 <= bytes.count else { return false }
            index += 4
            return true
        default:
            return false
        }
    }

    // MARK: Overpass API Fallback

    private func overpassFeatures(along route: [CLLocationCoordinate2D], radius: Int) async throws -> MapFeatures {
        let line = Self.thin(route, maxPoints: 45)
            .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }
            .joined(separator: ",")
        let types = "motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street|service|motorway_link|trunk_link|primary_link|secondary_link|tertiary_link"
        let query = """
        [out:json][timeout:10];
        (
          way["highway"~"^(\(types))$"](around:\(radius),\(line));
          way["natural"="water"](around:250,\(line));
          way["waterway"="riverbank"](around:250,\(line));
          relation["natural"="water"](around:250,\(line));
          way["leisure"~"^(park|garden|pitch)$"](around:200,\(line));
          node["place"~"^(suburb|quarter|neighbourhood)$"]["name"](around:700,\(line));
          nwr["amenity"~"^(hospital|fuel|school|university|marketplace)$"]["name"](around:150,\(line));
          node["highway"~"^(traffic_signals|speed_camera)$"](around:35,\(line));
        );
        out geom;
        """

        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var lastError: Error = URLError(.cannotLoadFromNetwork)
        for endpoint in endpoints {
            do {
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data(("data=" + encoded).utf8)
                request.timeoutInterval = 25
                let (data, response) = try await URLSession.shared.data(for: request)
                // A busy server answers 429/504 with an HTML page: treat that as a failure and try the next one.
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "\(endpoint.host ?? "overpass") HTTP \(http.statusCode)"])
                }
                return try Self.parse(data)
            } catch {
                lastError = error
                if Task.isCancelled { throw error }
            }
        }
        throw lastError
    }

    /// Lightweight query for traffic lights & speed cameras directly along the route (non-blocking).
    func trafficSignals(along route: [CLLocationCoordinate2D]) async -> [MapSignal] {
        guard route.count >= 2 else { return [] }
        let line = Self.thin(route, maxPoints: 45)
            .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }
            .joined(separator: ",")
        let query = """
        [out:json][timeout:12];
        (
          node["highway"="traffic_signals"](around:40,\(line));
          node["highway"="speed_camera"](around:50,\(line));
          node["enforcement"~"^(maxspeed|traffic_signals)$"](around:50,\(line));
        );
        out body;
        """
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        for endpoint in endpoints {
            do {
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data(("data=" + encoded).utf8)
                request.timeoutInterval = 14
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                let parsed = try Self.parse(data)
                return Self.deduplicateSignals(parsed.signals)
            } catch {
                if Task.isCancelled { return [] }
            }
        }
        return []
    }

    static func deduplicateSignals(_ raw: [MapSignal]) -> [MapSignal] {
        var kept: [MapSignal] = []
        for s in raw {
            let loc = CLLocation(latitude: s.location.latitude, longitude: s.location.longitude)
            let dup = kept.contains { existing in
                existing.kind == s.kind &&
                loc.distance(from: CLLocation(latitude: existing.location.latitude, longitude: existing.location.longitude)) < 35
            }
            if !dup { kept.append(s) }
        }
        return kept
    }

    /// "50" → 50, "50 mph" → 80; "VN:urban", "none", "signals"... → nil.
    static func parseMaxspeed(_ raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let first = raw.split(separator: ";").first.map(String.init) ?? raw
        let digits = first.prefix { $0.isNumber }
        guard let value = Int(digits), value >= 5, value <= 150 else { return nil }
        if first.lowercased().contains("mph") { return Int((Double(value) * 1.609).rounded()) }
        return value
    }

    static func placeKind(_ tags: [String: String]) -> String? {
        if tags["place"] != nil { return "a" }
        switch tags["amenity"] {
        case "hospital": return "h"
        case "fuel": return "f"
        case "school", "university": return "s"
        case "marketplace": return "m"
        default: break
        }
        if tags["tourism"] != nil { return "l" }
        return nil
    }

    static func isGreen(_ tags: [String: String]) -> Bool {
        tags["leisure"] != nil || tags["landuse"] != nil || tags["natural"] == "wood"
    }

    static func parse(_ data: Data) throws -> MapFeatures {
        let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
        var result = MapFeatures()
        for element in response.elements {
            let tags = element.tags ?? [:]
            if element.type == "node", let lat = element.lat, let lon = element.lon {
                let hw = tags["highway"]
                let enf = tags["enforcement"]
                if hw == "traffic_signals" || hw == "speed_camera" || enf == "maxspeed" || enf == "traffic_signals" {
                    let isCam = hw == "speed_camera" || enf == "maxspeed"
                    let kind: MapSignal.Kind = isCam ? .speedCamera : .trafficLight
                    let label = tags["name"] ?? (isCam ? L("Camera phạt nguội", "Speed camera") : L("Đèn giao thông", "Traffic light"))
                    result.signals.append(MapSignal(kind: kind, name: label, location: CLLocationCoordinate2D(latitude: lat, longitude: lon)))
                    continue
                }
            }
            if let kind = placeKind(tags), let name = tags["name"], !name.isEmpty {
                let point = element.lat.flatMap { lat in element.lon.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
                    ?? element.centre
                if let point { result.places.append(MapPlace(kind: kind, name: name, location: point)) }
                if element.type == "node" { continue }
            }
            if let highway = tags["highway"], element.type == "way" {
                guard let geometry = element.geometry, geometry.count >= 2 else { continue }
                result.roads.append(RoadLine(cls: roadClass(highway),
                                             name: tags["name"],
                                             points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
                                             maxspeed: parseMaxspeed(tags["maxspeed"])))
            } else if element.type == "way", isGreen(tags) {
                guard let geometry = element.geometry, geometry.count >= 4 else { continue }
                result.green.append(WaterArea(points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }))
                if tags["leisure"] == "park", let name = tags["name"], !name.isEmpty, let c = element.centre {
                    result.places.append(MapPlace(kind: "p", name: name, location: c))
                }
            } else if element.type == "way", tags["natural"] == "water" || tags["waterway"] == "riverbank" {
                guard let geometry = element.geometry, geometry.count >= 4 else { continue }
                result.water.append(WaterArea(points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }))
            } else if element.type == "relation", tags["natural"] == "water" {
                let outers = (element.members ?? []).filter { $0.role != "inner" }.compactMap { member -> [CLLocationCoordinate2D]? in
                    guard let g = member.geometry, g.count >= 2 else { return nil }
                    return g.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                }
                for ring in joinRings(outers) where ring.count >= 4 {
                    result.water.append(WaterArea(points: ring))
                }
            }
        }
        return result
    }

    /// Greedily chains way segments that share end points into rings.
    static func joinRings(_ segments: [[CLLocationCoordinate2D]]) -> [[CLLocationCoordinate2D]] {
        func same(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
            abs(a.latitude - b.latitude) < 1e-7 && abs(a.longitude - b.longitude) < 1e-7
        }
        var pool = segments
        var rings: [[CLLocationCoordinate2D]] = []
        while !pool.isEmpty {
            var ring = pool.removeFirst()
            var extended = true
            while extended, let last = ring.last, let first = ring.first, !same(first, last) || ring.count < 3 {
                extended = false
                for i in pool.indices {
                    let seg = pool[i]
                    if same(seg.first!, last) {
                        ring += seg.dropFirst(); pool.remove(at: i); extended = true; break
                    } else if same(seg.last!, last) {
                        ring += seg.reversed().dropFirst(); pool.remove(at: i); extended = true; break
                    }
                }
            }
            rings.append(ring)
        }
        return rings
    }

    /// Keeps at most `maxPoints` evenly spaced points so queries stay short.
    static func thin(_ points: [CLLocationCoordinate2D], maxPoints: Int) -> [CLLocationCoordinate2D] {
        guard points.count > maxPoints, maxPoints >= 2 else { return points }
        var result: [CLLocationCoordinate2D] = []
        let step = Double(points.count - 1) / Double(maxPoints - 1)
        for i in 0..<maxPoints {
            result.append(points[Int((Double(i) * step).rounded())])
        }
        return result
    }
}

private struct OverpassResponse: Decodable {
    let elements: [Element]

    struct Element: Decodable {
        let type: String
        let tags: [String: String]?
        let geometry: [Point]?
        let members: [Member]?
        let lat: Double?
        let lon: Double?
        let bounds: Bounds?

        var centre: CLLocationCoordinate2D? {
            guard let b = bounds else { return nil }
            return CLLocationCoordinate2D(latitude: (b.minlat + b.maxlat) / 2, longitude: (b.minlon + b.maxlon) / 2)
        }
    }

    struct Bounds: Decodable {
        let minlat: Double
        let minlon: Double
        let maxlat: Double
        let maxlon: Double
    }

    struct Member: Decodable {
        let role: String?
        let geometry: [Point]?
    }

    struct Point: Decodable {
        let lat: Double
        let lon: Double
    }
}
