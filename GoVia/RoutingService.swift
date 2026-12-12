import CoreLocation
import Foundation

/// Travel modes. Both use the car profile of the free FOSSGIS OSRM server (routing.openstreetmap.de),
/// which has no motorbike profile; the watch uses the mode for its icon and ETA.
enum TravelMode: String, CaseIterable, Identifiable {
    case moto
    case car

    var id: String { rawValue }

    var label: String {
        switch self {
        case .moto: return L("Xe máy", "Motorbike")
        case .car: return L("Ô tô", "Car")
        }
    }

    var symbol: String {
        switch self {
        case .moto: return "scooter"
        case .car: return "car.fill"
        }
    }

    /// OSRM profile on routing.openstreetmap.de.
    var osrmProfile: String { "car" }
}

/// One maneuver: drive `distance` metres along the previous street, then do `direction` onto `street`.
struct RouteTurn: Equatable {
    var direction: String      // left, right, sharp_left, sharp_right, straight, uturn, arrive
    var distance: Double       // metres from the previous maneuver to this one
    var street: String         // street name after the maneuver (destination name for "arrive")
    var location: CLLocationCoordinate2D

    static func == (a: RouteTurn, b: RouteTurn) -> Bool {
        a.direction == b.direction && a.distance == b.distance && a.street == b.street
            && a.location.latitude == b.location.latitude && a.location.longitude == b.location.longitude
    }
}

/// Where a route's path came from. The drawn line and the turns always come from OSRM (OpenStreetMap,
/// the same roads the watch draws); `.apple` means the path follows a route suggested by Apple Maps.
enum RouteSource: String {
    case osm
    case apple
    case valhalla
    /// Valhalla on the FOSSGIS server (no offline map).
    case valhallaOnline
}

struct RouteResult {
    var coordinates: [CLLocationCoordinate2D]
    var distance: Double   // metres
    var duration: Double   // seconds
    var turns: [RouteTurn]
    var source: RouteSource = .osm
    /// Keeps the rider's choice when more routes are added to the list.
    var id = UUID()
}

enum RoutingError: LocalizedError {
    case noRoute
    case server(String)

    var errorDescription: String? {
        switch self {
        case .noRoute: return L("Không tìm được đường đến điểm này.", "No route to this place.")
        case .server(let msg): return L("Lỗi máy chủ tìm đường: \(msg)", "Routing server error: \(msg)")
        }
    }
}

/// Calls the open-source OSRM router. The FOSSGIS servers are free for fair use;
/// switch `baseURL` to your own OSRM/GraphHopper server before publishing widely.
struct RoutingService {
    var baseURL = URL(string: "https://routing.openstreetmap.de")!
    var timeout: TimeInterval = 20
    /// FOSSGIS's Valhalla server, used before OSRM when the offline map is not there: it has a real motorbike
    /// profile ("motorcycle"), so alleys marked "motorcycles only" are used and a route starts on the rider's own
    /// alley. OSRM has only car, bike and foot, and routed motorbikes as cars.
    var valhallaURL = URL(string: "https://valhalla1.openstreetmap.de/route")!

    /// Routes from the Valhalla server; throws when it is down, busy or finds nothing (then OSRM is asked).
    private func onlineValhalla(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D,
                                via vias: [(CLLocationCoordinate2D, Double)] = [], mode: TravelMode,
                                heading: Double?, alternates: Int) async throws -> [RouteResult] {
        var request = URLRequest(url: valhallaURL)
        request.httpMethod = "POST"
        request.httpBody = Data(ValhallaRouter.buildRequestJSON(from: start, to: end, via: vias, mode: mode,
                                                                heading: heading, alternates: alternates).utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        // Not long: OSRM is still there.
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8)
        else { throw RoutingError.noRoute }
        return try ValhallaRouter.parseAll(text).map { var r = $0; r.source = .valhallaOnline; return r }
    }

    /// `heading` (degrees, 0 = north) is the direction the rider is moving. When given, OSRM must
    /// start on a road going that way, so a reroute continues ahead instead of asking for a U-turn.
    /// If no road fits that heading, the route is asked again without it.
    func route(from start: CLLocationCoordinate2D,
               to end: CLLocationCoordinate2D,
               mode: TravelMode,
               heading: Double? = nil) async throws -> RouteResult {
        if ValhallaRouter.shared.isAvailable {
            if let offline = try? await ValhallaRouter.shared.route(from: start, to: end, mode: mode, heading: heading) {
                return Self.calibrateVietnamDuration(offline, mode: mode)
            }
        }
        if let heading, let online = try? await onlineValhalla(from: start, to: end, mode: mode, heading: heading, alternates: 0).first {
            return Self.calibrateVietnamDuration(online, mode: mode)
        }
        if let online = try? await onlineValhalla(from: start, to: end, mode: mode, heading: nil, alternates: 0).first {
            return Self.calibrateVietnamDuration(online, mode: mode)
        }
        if let heading {
            do {
                let r = try await fetch(Self.url(base: baseURL, from: start, to: end, mode: mode, heading: heading))
                return Self.calibrateVietnamDuration(r, mode: mode)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError {
                throw error   // network problem: asking again without heading will not help
            } catch {
                // NoSegment / NoRoute with that heading: fall through.
            }
        }
        let r = try await fetch(Self.url(base: baseURL, from: start, to: end, mode: mode, heading: nil))
        return Self.calibrateVietnamDuration(r, mode: mode)
    }

    /// Up to `maxAlternatives` different routes, the fastest first, so the rider can pick one.
    /// OSRM often finds only one or two in a small area; the list is never empty.
    func routes(from start: CLLocationCoordinate2D,
                to end: CLLocationCoordinate2D,
                mode: TravelMode) async throws -> [RouteResult] {
        if ValhallaRouter.shared.isAvailable {
            if let offline = try? await ValhallaRouter.shared.routes(from: start, to: end, mode: mode),
               !offline.isEmpty {
                let calibrated = offline.map { Self.calibrateVietnamDuration($0, mode: mode) }
                return Self.filterReasonableAlternatives(calibrated)
            }
        }
        if let online = try? await onlineValhalla(from: start, to: end, mode: mode, heading: nil, alternates: 2),
           !online.isEmpty {
            return Self.filterReasonableAlternatives(online.map { Self.calibrateVietnamDuration($0, mode: mode) })
        }
        guard let url = Self.url(base: baseURL, from: start, to: end, mode: mode, heading: nil, alternatives: true)
        else { throw RoutingError.noRoute }
        let raw = try Self.parseAll(try await download(url))
        let calibrated = raw.map { Self.calibrateVietnamDuration($0, mode: mode) }
        return Self.filterReasonableAlternatives(calibrated)
    }

    static let maxAlternatives = 3

    /// A route that passes `vias` (each with the direction to pass it in, degrees), in order.
    /// Used to follow another router's path on OpenStreetMap roads.
    func route(from start: CLLocationCoordinate2D,
               to end: CLLocationCoordinate2D,
               via vias: [(CLLocationCoordinate2D, Double)],
               mode: TravelMode) async throws -> RouteResult {
        if ValhallaRouter.shared.isAvailable {
            if let offline = try? await ValhallaRouter.shared.route(from: start, to: end, via: vias, mode: mode) {
                return Self.calibrateVietnamDuration(offline, mode: mode)
            }
        }
        if let online = try? await onlineValhalla(from: start, to: end, via: vias, mode: mode, heading: nil, alternates: 0).first {
            return Self.calibrateVietnamDuration(online, mode: mode)
        }
        guard let url = Self.viaURL(base: baseURL, from: start, to: end, via: vias, mode: mode)
        else { throw RoutingError.noRoute }
        let r = try Self.parse(try await download(url))
        return Self.calibrateVietnamDuration(r, mode: mode)
    }

    /// Adjusts raw router ETA (OSRM/Valhalla assume free-flow maxspeed) to realistic Vietnam urban/suburban
    /// riding & driving times (accounting for traffic lights, intersections, turns and urban average speeds).
    static func calibrateVietnamDuration(_ route: RouteResult, mode: TravelMode) -> RouteResult {
        var out = route
        let distM = max(1.0, route.distance)
        // Smooth blend between urban factor (<= 12 km) and highway factor (> 25 km).
        let urbanRatio = max(0.0, min(1.0, (25_000.0 - distM) / 13_000.0))
        let urbanFactor = mode == .moto ? 1.48 : 1.42
        let highwayFactor = mode == .moto ? 1.24 : 1.18
        let factor = highwayFactor + (urbanFactor - highwayFactor) * urbanRatio

        let realTurns = route.turns.filter { $0.direction != "arrive" && $0.direction != "straight" }.count
        let intersectionPenalty = Double(realTurns) * 12.0

        // Cap unrealistic urban average speed (<= 30 km/h motorbike, <= 33 km/h car inside cities).
        let maxAvgMps: Double = mode == .moto
            ? (30.0 / 3.6 + (1.0 - urbanRatio) * (20.0 / 3.6))
            : (33.0 / 3.6 + (1.0 - urbanRatio) * (27.0 / 3.6))
        let minRealisticSec = distM / maxAvgMps

        let scaled = route.duration * factor + intersectionPenalty
        out.duration = max(scaled, minRealisticSec)
        return out
    }

    /// Sorts routes shortest-first and keeps only meaningful alternatives whose distance is within ~10%
    /// (+250 m for very short trips) of the shortest offered route, eliminating huge detours.
    static func filterReasonableAlternatives(_ routes: [RouteResult]) -> [RouteResult] {
        guard routes.count > 1 else { return routes }
        let sorted = routes.sorted { $0.distance < $1.distance }
        let shortest = sorted[0].distance
        let maxAllowedDist = shortest * 1.10 + 250.0
        return sorted.filter { $0.distance <= maxAllowedDist }
    }

    static func viaURL(base: URL, from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D,
                       via vias: [(CLLocationCoordinate2D, Double)], mode: TravelMode) -> URL? {
        let points = [start] + vias.map(\.0) + [end]
        let coords = points.map { String(format: "%.6f,%.6f", $0.longitude, $0.latitude) }.joined(separator: ";")
        // Each via point is passed in the given direction (±45°) and snapped within 30 m;
        // continue_straight stops OSRM from turning around at a via point.
        let bearings = ([""] + vias.map { "\((Int($0.1.rounded()) % 360 + 360) % 360),45" } + [""]).joined(separator: ";")
        let radiuses = (["unlimited"] + vias.map { _ in "30" } + ["unlimited"]).joined(separator: ";")
        let query = "?overview=full&geometries=geojson&steps=true&continue_straight=true"
            + "&bearings=\(bearings)&radiuses=\(radiuses)"
        return URL(string: "\(base.absoluteString)/routed-\(mode.osrmProfile)/route/v1/driving/\(coords)" + query)
    }

    static func url(base: URL, from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D,
                    mode: TravelMode, heading: Double?, alternatives: Bool = false) -> URL? {
        let coords = String(format: "%.6f,%.6f;%.6f,%.6f",
                            start.longitude, start.latitude, end.longitude, end.latitude)
        var query = "?overview=full&geometries=geojson&steps=true"
        if let heading, heading.isFinite {
            let h = (Int(heading.rounded()) % 360 + 360) % 360
            // ±60° around the heading for the start, any direction at the destination;
            // snap the start within 40 m so a GPS fix beside the road still finds it.
            query += "&bearings=\(h),60;&radiuses=40;unlimited"
        }
        if alternatives { query += "&alternatives=\(maxAlternatives)" }
        return URL(string: "\(base.absoluteString)/routed-\(mode.osrmProfile)/route/v1/driving/\(coords)" + query)
    }

    private func fetch(_ url: URL?) async throws -> RouteResult {
        guard let url else { throw RoutingError.noRoute }
        return try Self.parse(try await download(url))
    }

    private func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = timeout

        let (data, _) = try await URLSession.shared.data(for: request)
        return data
    }

    static func parse(_ data: Data) throws -> RouteResult {
        try parseAll(data)[0]
    }

    /// Every route in the answer, in OSRM's order (fastest first), at most `maxAlternatives`.
    static func parseAll(_ data: Data) throws -> [RouteResult] {
        let response = try JSONDecoder().decode(OSRMResponse.self, from: data)
        guard response.code == "Ok" else { throw RoutingError.server(response.message ?? response.code) }
        let routes = (response.routes ?? []).prefix(maxAlternatives).map(convert)
        guard !routes.isEmpty else { throw RoutingError.noRoute }
        return Array(routes)
    }

    private static func convert(_ route: OSRMResponse.Route) -> RouteResult {
        let coordinates = route.geometry.coordinates.compactMap { pair -> CLLocationCoordinate2D? in
            pair.count >= 2 ? CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0]) : nil
        }

        // OSRM step k: maneuver at its start, then `distance` metres along `name`.
        // Watch turn k: travel steps[k].distance, then steps[k+1].maneuver onto steps[k+1].name.
        // A route through via points has one leg per stretch. A via point is not a real stop:
        // drop its "arrive" and turn its "depart" into "keep going" so its length is kept.
        var steps: [OSRMResponse.Step] = []
        let lastLeg = route.legs.count - 1
        for (index, leg) in route.legs.enumerated() {
            for step in leg.steps {
                if index < lastLeg && step.maneuver.type == "arrive" { continue }
                if index > 0 && step.maneuver.type == "depart" {
                    steps.append(OSRMResponse.Step(distance: step.distance, name: step.name,
                                                   maneuver: .init(type: "continue", modifier: "straight",
                                                                   location: step.maneuver.location)))
                    continue
                }
                steps.append(step)
            }
        }
        var turns: [RouteTurn] = []
        var pending = 0.0
        if steps.count >= 2 {
            for k in 0..<(steps.count - 1) {
                pending += steps[k].distance
                let next = steps[k + 1]
                let mType = next.maneuver.type
                let mMod = next.maneuver.modifier

                // Roundabout exit is always a right-hand bend onto the exit road; the entry maneuver
                // already emitted the true entry->exit direction, so never emit a duplicate turn here.
                if mType == "exit roundabout" || mType == "exit rotary" {
                    continue
                }

                var direction = Self.direction(type: mType, modifier: mMod)
                var streetName = next.name
                let loc = next.maneuver.location
                let turnCoord = CLLocationCoordinate2D(latitude: loc.count > 1 ? loc[1] : 0,
                                                       longitude: loc.first ?? 0)

                if mType == "roundabout" || mType == "rotary" || mType == "roundabout turn" {
                    // Always infer the true entry->exit turn direction from road geometry; OSRM's
                    // entry modifier is often "right"/"slight right" even when going straight through.
                    var exitCoord: CLLocationCoordinate2D? = nil
                    if k + 2 < steps.count {
                        let after = steps[k + 2]
                        if after.maneuver.type == "exit roundabout" || after.maneuver.type == "exit rotary" {
                            if after.maneuver.location.count > 1 {
                                exitCoord = CLLocationCoordinate2D(latitude: after.maneuver.location[1],
                                                                   longitude: after.maneuver.location[0])
                            }
                            if streetName.isEmpty, !after.name.isEmpty {
                                streetName = after.name
                            }
                        }
                    }
                    if loc.count > 1 {
                        direction = Self.inferRoundaboutDirection(
                            coordinates: coordinates,
                            enterAt: turnCoord,
                            exitAt: exitCoord
                        )
                    }
                } else if (mMod == "slight right" || mMod == "slight left")
                    && ((!streetName.isEmpty && streetName == steps[k].name) || mType == "continue" || mType == "new name"),
                          loc.count > 1 {
                    // Ignore minor lane shifts / underpass bypass bends (< 35 deg) on the same street.
                    let bend = abs(Self.localTurnDelta(coordinates: coordinates, at: turnCoord))
                    if bend < 35 {
                        direction = "straight"
                    }
                }

                let isNoise = (mType == "new name" || mType == "continue") && direction == "straight"
                if isNoise {
                    continue   // same road keeps going: fold its length into the next real turn
                }
                // Suppress redundant "straight" turn when staying on the exact same street (non-roundabout)
                if direction == "straight" && mType != "roundabout" && mType != "rotary" && mType != "roundabout turn"
                    && !streetName.isEmpty && streetName == steps[k].name {
                    continue
                }
                turns.append(RouteTurn(direction: direction,
                                       distance: pending,
                                       street: streetName,
                                       location: turnCoord))
                pending = 0
            }
        }
        return RouteResult(coordinates: coordinates, distance: route.distance, duration: route.duration, turns: turns)
    }

    static func direction(type: String, modifier: String?) -> String {
        if type == "arrive" { return "arrive" }
        switch modifier ?? "straight" {
        case "left", "slight left": return "left"
        case "right", "slight right": return "right"
        case "sharp left": return "sharp_left"
        case "sharp right": return "sharp_right"
        case "uturn": return "uturn"
        default: return "straight"
        }
    }

    private static func localTurnDelta(coordinates: [CLLocationCoordinate2D], at target: CLLocationCoordinate2D) -> Double {
        guard coordinates.count >= 4 else { return 0 }
        var bestIdx = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (i, c) in coordinates.enumerated() {
            let d = hypot((c.latitude - target.latitude) * 111_320.0,
                          (c.longitude - target.longitude) * 111_320.0 * cos(target.latitude * .pi / 180.0))
            if d < bestDist { bestDist = d; bestIdx = i }
        }
        func distM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            hypot((b.latitude - a.latitude) * 111_320.0,
                  (b.longitude - a.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0))
        }
        func brg(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            let dy = (b.latitude - a.latitude) * 111_320.0
            let dx = (b.longitude - a.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0)
            return atan2(dx, dy) * 180.0 / .pi
        }
        var inIdx = max(0, bestIdx - 1)
        while inIdx > 0 && distM(coordinates[inIdx], coordinates[bestIdx]) < 25 { inIdx -= 1 }
        var outIdx = min(coordinates.count - 1, bestIdx + 1)
        while outIdx < coordinates.count - 1 && distM(coordinates[bestIdx], coordinates[outIdx]) < 25 { outIdx += 1 }
        var delta = (brg(coordinates[bestIdx], coordinates[outIdx]) - brg(coordinates[inIdx], coordinates[bestIdx])).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return delta
    }

    private static func inferRoundaboutDirection(coordinates: [CLLocationCoordinate2D],
                                                 enterAt target: CLLocationCoordinate2D,
                                                 exitAt: CLLocationCoordinate2D?) -> String {
        guard coordinates.count >= 4 else { return "straight" }
        func nearestIdx(_ pt: CLLocationCoordinate2D, from startIdx: Int = 0) -> Int {
            var best = startIdx
            var bestD = Double.greatestFiniteMagnitude
            for i in startIdx..<coordinates.count {
                let c = coordinates[i]
                let d = hypot((c.latitude - pt.latitude) * 111_320.0,
                              (c.longitude - pt.longitude) * 111_320.0 * cos(pt.latitude * .pi / 180.0))
                if d < bestD { bestD = d; best = i }
            }
            return best
        }
        func distM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            hypot((b.latitude - a.latitude) * 111_320.0,
                  (b.longitude - a.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0))
        }
        func brg(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            let dy = (b.latitude - a.latitude) * 111_320.0
            let dx = (b.longitude - a.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0)
            return atan2(dx, dy) * 180.0 / .pi
        }
        let bestIdx = nearestIdx(target)
        // Skip ~15m entry flare right at the roundabout curb; measure true incoming road 55m -> 15m before entry.
        var inEnd = bestIdx
        while inEnd > 0 && distM(coordinates[inEnd], coordinates[bestIdx]) < 15 { inEnd -= 1 }
        var inStart = max(0, inEnd - 1)
        while inStart > 0 && distM(coordinates[inStart], coordinates[inEnd]) < 40 { inStart -= 1 }
        let inBearing = distM(coordinates[inStart], coordinates[inEnd]) >= 6
            ? brg(coordinates[inStart], coordinates[inEnd])
            : brg(coordinates[inStart], coordinates[bestIdx])

        var exitAnchor: Int
        if let exitAt {
            exitAnchor = min(coordinates.count - 1, max(bestIdx + 1, nearestIdx(exitAt, from: bestIdx)))
        } else {
            exitAnchor = min(coordinates.count - 1, bestIdx + 1)
            while exitAnchor < coordinates.count - 1 && distM(coordinates[bestIdx], coordinates[exitAnchor]) < 45 { exitAnchor += 1 }
        }
        // Skip ~15m exit flare; measure true outgoing road 15m -> 55m after exit.
        var outStart = exitAnchor
        while outStart < coordinates.count - 1 && distM(coordinates[exitAnchor], coordinates[outStart]) < 15 { outStart += 1 }
        var outEnd = min(coordinates.count - 1, outStart + 1)
        while outEnd < coordinates.count - 1 && distM(coordinates[outStart], coordinates[outEnd]) < 40 { outEnd += 1 }
        let outBearing = distM(coordinates[outStart], coordinates[outEnd]) >= 6
            ? brg(coordinates[outStart], coordinates[outEnd])
            : brg(coordinates[exitAnchor], coordinates[outEnd])

        var delta = (outBearing - inBearing).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        if abs(delta) >= 155 { return "uturn" }
        if delta >= 125 { return "sharp_right" }
        if delta >= 50 { return "right" }
        if delta <= -125 { return "sharp_left" }
        if delta <= -50 { return "left" }
        return "straight"
    }
}

private struct OSRMResponse: Decodable {
    let code: String
    let message: String?
    let routes: [Route]?

    struct Route: Decodable {
        let distance: Double
        let duration: Double
        let geometry: Geometry
        let legs: [Leg]
    }

    struct Geometry: Decodable {
        let coordinates: [[Double]]
    }

    struct Leg: Decodable {
        let steps: [Step]
    }

    struct Step: Decodable {
        let distance: Double
        let name: String
        let maneuver: Maneuver
    }

    struct Maneuver: Decodable {
        let type: String
        let modifier: String?
        let location: [Double]
    }
}

enum HTTP {
    /// Public OSM services ask for an identifying User-Agent (plain product token: nginx WAFs
    /// on some Overpass mirrors return 406 when "+https://..." appears in User-Agent).
    static let userAgent = "GoVia/1.1 (iOS)"
}
