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

struct RouteResult {
    var coordinates: [CLLocationCoordinate2D]
    var distance: Double   // metres
    var duration: Double   // seconds
    var turns: [RouteTurn]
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

    /// `heading` (degrees, 0 = north) is the direction the rider is moving. When given, OSRM must
    /// start on a road going that way, so a reroute continues ahead instead of asking for a U-turn.
    /// If no road fits that heading, the route is asked again without it.
    func route(from start: CLLocationCoordinate2D,
               to end: CLLocationCoordinate2D,
               mode: TravelMode,
               heading: Double? = nil) async throws -> RouteResult {
        if let heading {
            do {
                return try await fetch(Self.url(base: baseURL, from: start, to: end, mode: mode, heading: heading))
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError {
                throw error   // network problem: asking again without heading will not help
            } catch {
                // NoSegment / NoRoute with that heading: fall through.
            }
        }
        return try await fetch(Self.url(base: baseURL, from: start, to: end, mode: mode, heading: nil))
    }

    static func url(base: URL, from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D,
                    mode: TravelMode, heading: Double?) -> URL? {
        let coords = String(format: "%.6f,%.6f;%.6f,%.6f",
                            start.longitude, start.latitude, end.longitude, end.latitude)
        var query = "?overview=full&geometries=geojson&steps=true"
        if let heading, heading.isFinite {
            let h = (Int(heading.rounded()) % 360 + 360) % 360
            // ±60° around the heading for the start, any direction at the destination;
            // snap the start within 40 m so a GPS fix beside the road still finds it.
            query += "&bearings=\(h),60;&radiuses=40;unlimited"
        }
        return URL(string: "\(base.absoluteString)/routed-\(mode.osrmProfile)/route/v1/driving/\(coords)" + query)
    }

    private func fetch(_ url: URL?) async throws -> RouteResult {
        guard let url else { throw RoutingError.noRoute }
        var request = URLRequest(url: url)
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, _) = try await URLSession.shared.data(for: request)
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> RouteResult {
        let response = try JSONDecoder().decode(OSRMResponse.self, from: data)
        guard response.code == "Ok" else { throw RoutingError.server(response.message ?? response.code) }
        guard let route = response.routes?.first else { throw RoutingError.noRoute }

        let coordinates = route.geometry.coordinates.compactMap { pair -> CLLocationCoordinate2D? in
            pair.count >= 2 ? CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0]) : nil
        }

        // OSRM step k: maneuver at its start, then `distance` metres along `name`.
        // Watch turn k: travel steps[k].distance, then steps[k+1].maneuver onto steps[k+1].name.
        let steps = route.legs.flatMap { $0.steps }
        var turns: [RouteTurn] = []
        var pending = 0.0
        if steps.count >= 2 {
            for k in 0..<(steps.count - 1) {
                pending += steps[k].distance
                let next = steps[k + 1]
                let direction = Self.direction(type: next.maneuver.type, modifier: next.maneuver.modifier)
                let isNoise = (next.maneuver.type == "new name" || next.maneuver.type == "continue")
                    && direction == "straight"
                if isNoise {
                    continue   // same road keeps going: fold its length into the next real turn
                }
                let loc = next.maneuver.location
                turns.append(RouteTurn(direction: direction,
                                       distance: pending,
                                       street: next.name,
                                       location: CLLocationCoordinate2D(latitude: loc.count > 1 ? loc[1] : 0,
                                                                        longitude: loc.first ?? 0)))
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
    /// Public OSM services ask for an identifying User-Agent.
    static let userAgent = "GoVia-iOS/1.0 (+https://github.com/voquangnha1998/FitNav-iOS)"
}
