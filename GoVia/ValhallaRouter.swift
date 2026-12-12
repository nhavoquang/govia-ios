import CoreLocation
import Foundation
import Valhalla
import ValhallaConfigModels

/// Runs Valhalla's C++ routing engine completely offline on the iPhone against the downloaded
/// `vietnam-valhalla.tar` tile extract (`mmap`, zero server cost, < 50 ms reroutes, true motorbike profile).
final class ValhallaRouter: @unchecked Sendable {
    static let shared = ValhallaRouter()

    private let queue = DispatchQueue(label: "com.nhavo.govia.valhalla", qos: .userInitiated)
    private let lock = NSLock()
    private var engine: Valhalla?
    private var loadedTarPath: String?

    /// True when at least one offline Vietnam region is downloaded and offline routing is enabled.
    var isAvailable: Bool {
        OfflineMapManager.isOfflinePreferred && OfflineMapManager.hasAnyInstalledRegion
    }

    func close() {
        lock.lock()
        let old = engine
        engine = nil
        loadedTarPath = nil
        lock.unlock()
        old?.close()
    }

    func reload() {
        close()
    }

    /// Computes primary + up to 2 alternative offline routes.
    func routes(from start: CLLocationCoordinate2D,
                to end: CLLocationCoordinate2D,
                mode: TravelMode) async throws -> [RouteResult] {
        guard let tarURL = OfflineMapManager.tarURLCovering(start: start, end: end) else {
            throw RoutingError.noRoute
        }
        let req = Self.buildRequestJSON(from: start, to: end, via: [], mode: mode, heading: nil, alternates: 2)
        let raw = try await runRaw(req, tarURL: tarURL)
        return try Self.parseAll(raw)
    }

    /// Computes a single offline route (used for fast < 50 ms reroutes with optional heading).
    func route(from start: CLLocationCoordinate2D,
               to end: CLLocationCoordinate2D,
               mode: TravelMode,
               heading: Double? = nil) async throws -> RouteResult {
        guard let tarURL = OfflineMapManager.tarURLCovering(start: start, end: end) else {
            throw RoutingError.noRoute
        }
        if let heading, heading.isFinite {
            let headedReq = Self.buildRequestJSON(from: start, to: end, via: [], mode: mode, heading: heading, alternates: 0)
            if let raw = try? await runRaw(headedReq, tarURL: tarURL), let first = (try? Self.parseAll(raw))?.first {
                return first
            }
        }
        let req = Self.buildRequestJSON(from: start, to: end, via: [], mode: mode, heading: nil, alternates: 0)
        let raw = try await runRaw(req, tarURL: tarURL)
        guard let first = try Self.parseAll(raw).first else { throw RoutingError.noRoute }
        return first
    }

    /// Computes an offline route passing through intermediate `via` waypoints.
    func route(from start: CLLocationCoordinate2D,
               to end: CLLocationCoordinate2D,
               via vias: [(CLLocationCoordinate2D, Double)],
               mode: TravelMode) async throws -> RouteResult {
        guard let tarURL = OfflineMapManager.tarURLCovering(start: start, end: end) else {
            throw RoutingError.noRoute
        }
        let req = Self.buildRequestJSON(from: start, to: end, via: vias, mode: mode, heading: nil, alternates: 0)
        let raw = try await runRaw(req, tarURL: tarURL)
        guard let first = try Self.parseAll(raw).first else { throw RoutingError.noRoute }
        return first
    }

    private func runRaw(_ requestJSON: String, tarURL: URL) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let v = try self.ensureEngine(for: tarURL)
                    let response = try v.route(rawRequest: requestJSON)
                    continuation.resume(returning: response)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func ensureEngine(for tarURL: URL) throws -> Valhalla {
        let path = tarURL.path
        lock.lock()
        if let existing = engine, loadedTarPath == path {
            lock.unlock()
            return existing
        }
        let old = engine
        engine = nil
        loadedTarPath = nil
        lock.unlock()
        old?.close()

        guard FileManager.default.fileExists(atPath: path) else {
            throw RoutingError.noRoute
        }
        let config = try ValhallaConfig(tileExtractTar: tarURL)
        let created = try Valhalla(config)

        lock.lock()
        if let existing = engine, loadedTarPath == path {
            lock.unlock()
            created.close()
            return existing
        }
        engine = created
        loadedTarPath = path
        lock.unlock()
        return created
    }

    // MARK: - Request Builder

    static func buildRequestJSON(from start: CLLocationCoordinate2D,
                                 to end: CLLocationCoordinate2D,
                                 via vias: [(CLLocationCoordinate2D, Double)],
                                 mode: TravelMode,
                                 heading: Double?,
                                 alternates: Int) -> String {
        var locations: [[String: Any]] = []
        var origin: [String: Any] = ["lat": start.latitude, "lon": start.longitude, "type": "break"]
        if let heading, heading.isFinite {
            origin["heading"] = (Int(heading.rounded()) % 360 + 360) % 360
            origin["heading_tolerance"] = 60
        }
        locations.append(origin)

        for (coord, bearing) in vias {
            var wp: [String: Any] = ["lat": coord.latitude, "lon": coord.longitude, "type": "through"]
            if bearing.isFinite {
                wp["heading"] = (Int(bearing.rounded()) % 360 + 360) % 360
                wp["heading_tolerance"] = 50
            }
            locations.append(wp)
        }
        locations.append(["lat": end.latitude, "lon": end.longitude, "type": "break"])

        let costing: String
        let costingOptions: [String: Any]
        switch mode {
        case .moto:
            // Vietnam motorbike profile: avoid expressways (cao tốc), allow urban streets & alleys.
            // "motorcycle", not "motor_scooter": Vietnamese alleys are often tagged motor_vehicle=no + motorcycle=yes,
            // and motor_scooter follows the moped tags, so it left those alleys out (and started routes beside the rider).
            costing = "motorcycle"
            costingOptions = [
                "motorcycle": [
                    "use_highways": 0.0,
                    "top_speed": 60,
                    "use_ferry": 0.5
                ]
            ]
        case .car:
            costing = "auto"
            costingOptions = [
                "auto": [
                    "use_ferry": 0.5
                ]
            ]
        }

        var payload: [String: Any] = [
            "locations": locations,
            "costing": costing,
            "costing_options": costingOptions,
            "units": "kilometers",
            "directions_options": ["language": L10n.code == "vi" ? "vi-VN" : "en-US"]
        ]
        if alternates > 0 {
            payload["alternates"] = alternates
        }

        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    // MARK: - Response Parser (Valhalla JSON -> GoVia RouteResult)

    static func parseAll(_ jsonString: String) throws -> [RouteResult] {
        guard let data = jsonString.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RoutingError.noRoute
        }
        var results: [RouteResult] = []
        if let trip = root["trip"] as? [String: Any], let route = parseTrip(trip) {
            results.append(route)
        }
        if let alts = root["alternates"] as? [[String: Any]] {
            for alt in alts {
                if let trip = alt["trip"] as? [String: Any], let route = parseTrip(trip) {
                    results.append(route)
                }
            }
        }
        guard !results.isEmpty else { throw RoutingError.noRoute }
        return results
    }

    private static func parseTrip(_ trip: [String: Any]) -> RouteResult? {
        guard let legs = trip["legs"] as? [[String: Any]], !legs.isEmpty else { return nil }
        var allCoords: [CLLocationCoordinate2D] = []
        var turns: [RouteTurn] = []
        var totalMeters = 0.0
        var totalSeconds = 0.0
        var pendingDistance = 0.0

        for leg in legs {
            guard let shape = leg["shape"] as? String else { continue }
            let legCoords = decodePolyline6(shape)
            guard !legCoords.isEmpty else { continue }

            if allCoords.isEmpty {
                allCoords.append(contentsOf: legCoords)
            } else {
                allCoords.append(contentsOf: legCoords.dropFirst())
            }

            if let summary = leg["summary"] as? [String: Any] {
                totalMeters += (summary["length"] as? Double ?? 0) * 1000.0
                totalSeconds += summary["time"] as? Double ?? 0
            }

            let maneuvers = leg["maneuvers"] as? [[String: Any]] ?? []
            var prevStreet = ""
            var idx = 0
            while idx < maneuvers.count {
                let m = maneuvers[idx]
                let type = m["type"] as? Int ?? 0
                let segMeters = (m["length"] as? Double ?? 0) * 1000.0
                let names = m["street_names"] as? [String] ?? []
                var street = names.first ?? ""
                let beginIdx = min(max(0, m["begin_shape_index"] as? Int ?? 0), legCoords.count - 1)
                let endIdx = min(max(beginIdx, m["end_shape_index"] as? Int ?? beginIdx), legCoords.count - 1)
                let coord = legCoords[beginIdx]

                // Skip the initial "Start" maneuver (type 1..3), carry its distance to the first real turn.
                if idx == 0 && (type == 1 || type == 2 || type == 3) {
                    prevStreet = street
                    pendingDistance += segMeters
                    idx += 1
                    continue
                }

                // Standalone roundabout exit (type 27) should never emit a duplicate turn.
                if type == 27 {
                    if !street.isEmpty { prevStreet = street }
                    pendingDistance += segMeters
                    idx += 1
                    continue
                }

                // Valhalla roundabout: type 26 = kRoundaboutEnter, type 27 = kRoundaboutExit.
                // Compute real entry->exit turn direction from road geometry and merge the exit name
                // so roundabouts show the true direction ("Đi thẳng / Rẽ phải / Rẽ trái / Quay đầu").
                var dir: String
                if type == 26 {
                    var exitEndIdx = endIdx
                    var exitSegMeters = 0.0
                    var mergedExit = false
                    if idx + 1 < maneuvers.count {
                        let nextM = maneuvers[idx + 1]
                        let nextType = nextM["type"] as? Int ?? 0
                        if nextType == 27 {
                            let nextNames = nextM["street_names"] as? [String] ?? []
                            if let exitStreet = nextNames.first, !exitStreet.isEmpty {
                                street = exitStreet
                            }
                            let nBegin = min(max(0, nextM["begin_shape_index"] as? Int ?? endIdx), legCoords.count - 1)
                            exitEndIdx = nBegin
                            exitSegMeters = (nextM["length"] as? Double ?? 0) * 1000.0
                            mergedExit = true
                        }
                    }
                    dir = roundaboutDirection(coords: legCoords, enterIdx: beginIdx, exitIdx: exitEndIdx)
                    let dist = pendingDistance
                    pendingDistance = segMeters + exitSegMeters
                    turns.append(RouteTurn(direction: dir, distance: dist, street: street, location: coord))
                    if !street.isEmpty { prevStreet = street }
                    idx += mergedExit ? 2 : 1
                    continue
                }

                dir = mapDirection(type)

                // Suppress false "right"/"left" turns on minor lane shifts / underpass bypasses (< 35 deg)
                // when staying on the same street (types 9=slight_right, 15=slight_left, 23=stay_right, 24=stay_left).
                if (type == 9 || type == 15 || type == 23 || type == 24)
                    && !street.isEmpty && street == prevStreet {
                    let bend = abs(localBendDeg(coords: legCoords, at: beginIdx))
                    if bend < 35 {
                        pendingDistance += segMeters
                        idx += 1
                        continue
                    }
                }

                // Fold straight "continue" maneuvers on the same street into the next real turn.
                if dir == "straight" && (type == 8 || type == 22) && !street.isEmpty && street == prevStreet {
                    pendingDistance += segMeters
                    idx += 1
                    continue
                }

                let dist = pendingDistance
                pendingDistance = segMeters

                if dir == "arrive" {
                    turns.append(RouteTurn(direction: "arrive", distance: dist, street: street, location: coord))
                } else {
                    turns.append(RouteTurn(direction: dir, distance: dist, street: street, location: coord))
                }
                if !street.isEmpty { prevStreet = street }
                idx += 1
            }
        }

        guard allCoords.count >= 2 else { return nil }
        if turns.last?.direction != "arrive" {
            turns.append(RouteTurn(direction: "arrive", distance: pendingDistance, street: "", location: allCoords.last!))
        }
        return RouteResult(
            coordinates: allCoords,
            distance: totalMeters,
            duration: totalSeconds,
            turns: turns,
            source: .valhalla
        )
    }

    /// Infers the true turn direction through a roundabout from the incoming road bearing
    /// before `enterIdx` to the outgoing road bearing after `exitIdx`.
    private static func roundaboutDirection(coords: [CLLocationCoordinate2D], enterIdx: Int, exitIdx: Int) -> String {
        guard coords.count >= 3 else { return "straight" }
        // Skip ~15m entry flare right at the roundabout curb; measure incoming road 55m -> 15m before entry.
        let enterPt = coords[enterIdx]
        var inEnd = enterIdx
        while inEnd > 0 && approxMeters(coords[inEnd], enterPt) < 15 {
            inEnd -= 1
        }
        var inStart = max(0, inEnd - 1)
        while inStart > 0 && approxMeters(coords[inStart], coords[inEnd]) < 40 {
            inStart -= 1
        }
        let inBearing = approxMeters(coords[inStart], coords[inEnd]) >= 6
            ? bearingDeg(from: coords[inStart], to: coords[inEnd])
            : bearingDeg(from: coords[inStart], to: enterPt)

        // Skip ~15m exit flare; measure outgoing road 15m -> 55m after exit.
        let exitAnchor = min(max(enterIdx + 1, exitIdx), coords.count - 1)
        let exitAnchorPt = coords[exitAnchor]
        var outStart = exitAnchor
        while outStart < coords.count - 1 && approxMeters(exitAnchorPt, coords[outStart]) < 15 {
            outStart += 1
        }
        var outEnd = min(coords.count - 1, outStart + 1)
        while outEnd < coords.count - 1 && approxMeters(coords[outStart], coords[outEnd]) < 40 {
            outEnd += 1
        }
        let outBearing: Double
        if outEnd > outStart && approxMeters(coords[outStart], coords[outEnd]) >= 6 {
            outBearing = bearingDeg(from: coords[outStart], to: coords[outEnd])
        } else {
            var prevOut = max(enterIdx, exitAnchor - 1)
            while prevOut > enterIdx && approxMeters(coords[prevOut], exitAnchorPt) < 30 {
                prevOut -= 1
            }
            outBearing = bearingDeg(from: coords[prevOut], to: exitAnchorPt)
        }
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

    private static func localBendDeg(coords: [CLLocationCoordinate2D], at idx: Int) -> Double {
        guard coords.count >= 3 else { return 0 }
        let pt = coords[idx]
        var inIdx = max(0, idx - 1)
        while inIdx > 0 && approxMeters(coords[inIdx], pt) < 25 { inIdx -= 1 }
        var outIdx = min(coords.count - 1, idx + 1)
        while outIdx < coords.count - 1 && approxMeters(pt, coords[outIdx]) < 25 { outIdx += 1 }
        var delta = (bearingDeg(from: pt, to: coords[outIdx]) - bearingDeg(from: coords[inIdx], to: pt)).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return delta
    }

    private static func approxMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dy = (b.latitude - a.latitude) * 111_320.0
        let dx = (b.longitude - a.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0)
        return hypot(dx, dy)
    }

    private static func bearingDeg(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let dy = (b.latitude - a.latitude) * 111_320.0
        let dx = (b.longitude - a.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0)
        return atan2(dx, dy) * 180.0 / .pi
    }

    /// Maps Valhalla maneuver type codes (1..37) to GoVia's 7 turn directions.
    private static func mapDirection(_ type: Int) -> String {
        switch type {
        case 4, 5, 6: return "arrive"
        case 12, 13: return "uturn"
        case 11, 21: return "sharp_right"
        case 14, 17: return "sharp_left"
        case 9, 10, 20, 23: return "right"
        case 15, 16, 18, 24: return "left"
        default: return "straight"
        }
    }

    /// Decodes Valhalla's precision-6 encoded polyline string into `CLLocationCoordinate2D` array.
    static func decodePolyline6(_ encoded: String) -> [CLLocationCoordinate2D] {
        var coords: [CLLocationCoordinate2D] = []
        let bytes = Array(encoded.utf8)
        var i = 0
        var lat: Int64 = 0
        var lon: Int64 = 0

        while i < bytes.count {
            var shift: Int64 = 0
            var result: Int64 = 0
            var b: Int64 = 0
            repeat {
                guard i < bytes.count else { break }
                b = Int64(bytes[i]) - 63
                i += 1
                result |= (b & 0x1F) << shift
                shift += 5
            } while b >= 0x20
            lat += (result & 1) != 0 ? ~(result >> 1) : (result >> 1)

            shift = 0
            result = 0
            repeat {
                guard i < bytes.count else { break }
                b = Int64(bytes[i]) - 63
                i += 1
                result |= (b & 0x1F) << shift
                shift += 5
            } while b >= 0x20
            lon += (result & 1) != 0 ? ~(result >> 1) : (result >> 1)

            coords.append(CLLocationCoordinate2D(latitude: Double(lat) / 1e6, longitude: Double(lon) / 1e6))
        }
        return coords
    }
}
