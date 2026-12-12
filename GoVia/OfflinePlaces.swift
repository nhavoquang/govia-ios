import CoreLocation
import Foundation
import SQLite3

/// Searches the downloaded place files (`places-<region>.sqlite`, built from Overture Maps places in govia-tiles):
/// shops, cafés, restaurants, offices and schools that OpenStreetMap often lacks in Vietnam. Works offline, in a few
/// milliseconds. The file keeps only places Overture is fairly sure of; see govia-tiles/scripts/build_places.py.
final class OfflinePlaces: @unchecked Sendable {
    static let shared = OfflinePlaces()

    private let queue = DispatchQueue(label: "com.nhavo.govia.places", qos: .userInitiated)
    private var dbs: [OfflineMapManager.RegionID: OpaquePointer] = [:]

    nonisolated static func fileURL(for region: OfflineMapManager.RegionID) -> URL {
        OfflineMapManager.directoryURL.appendingPathComponent("places-\(region.rawValue).sqlite")
    }

    nonisolated static func isInstalled(_ region: OfflineMapManager.RegionID) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: region).path)
    }

    /// Places whose name (or, when that finds too few, name or street address) holds every word typed; the last word
    /// may be unfinished. Nearest and most certain first. Empty when no place file covers `near`.
    func search(_ text: String, near: CLLocationCoordinate2D?, limit: Int = 8) async -> [Place] {
        let words = Self.fold(text).split(separator: " ").map(String.init)
        guard !words.isEmpty, words.joined().count >= 2 else { return [] }
        let terms = (words.dropLast().map { "\"\($0)\"" } + ["\"\(words.last!)\"*"]).joined(separator: " ")
        return await withCheckedContinuation { continuation in
            queue.async {
                guard let db = self.database(near: near) else { return continuation.resume(returning: []) }
                var out: [Place] = []
                var seen = Set<Int64>()
                for match in ["{n} : (\(terms))", terms] where out.count < limit {
                    for (id, place) in Self.query(db, match: match, near: near, limit: limit) where !seen.contains(id) {
                        seen.insert(id)
                        out.append(place)
                    }
                }
                continuation.resume(returning: Array(out.prefix(limit)))
            }
        }
    }

    /// Closes the files (before one is replaced or deleted).
    func close() {
        queue.sync {
            for db in dbs.values { sqlite3_close(db) }
            dbs.removeAll()
        }
    }

    // MARK: - Private (on `queue`)

    private func database(near: CLLocationCoordinate2D?) -> OpaquePointer? {
        let installed = OfflineMapManager.RegionID.allCases.filter { Self.isInstalled($0) }
        guard let region = near.flatMap({ n in installed.first { $0.contains(n) } }) ?? (near == nil ? installed.first : nil)
        else { return nil }
        if let db = dbs[region] { return db }
        var db: OpaquePointer?
        guard sqlite3_open_v2(Self.fileURL(for: region).path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let opened = db else {
            sqlite3_close(db)
            return nil
        }
        dbs[region] = opened
        return opened
    }

    private static func query(_ db: OpaquePointer, match: String, near: CLLocationCoordinate2D?, limit: Int) -> [(Int64, Place)] {
        // Squared distance, east-west shrunk by the latitude, made larger for less certain places.
        let sql = """
            SELECT p.id, p.name, p.addr, p.lat, p.lon FROM f JOIN p ON p.id = f.rowid WHERE f MATCH ?1
            ORDER BY ((p.lat - ?2) * (p.lat - ?2) + ((p.lon - ?3) * ?4) * ((p.lon - ?3) * ?4)) * (1.6 - p.conf) * (1.6 - p.conf)
            LIMIT ?5
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, match, -1, transient)
        sqlite3_bind_double(stmt, 2, near?.latitude ?? 16)
        sqlite3_bind_double(stmt, 3, near?.longitude ?? 107)
        sqlite3_bind_double(stmt, 4, cos((near?.latitude ?? 16) * .pi / 180))
        sqlite3_bind_int(stmt, 5, Int32(limit))
        var rows: [(Int64, Place)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let name = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let addr = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let coord = CLLocationCoordinate2D(latitude: sqlite3_column_double(stmt, 3), longitude: sqlite3_column_double(stmt, 4))
            rows.append((sqlite3_column_int64(stmt, 0), Place(name: name, detail: addr, coordinate: coord)))
        }
        return rows
    }

    /// Lower case without Vietnamese accents, words split by anything else: the same as `fold` in build_places.py.
    static func fold(_ s: String) -> String {
        let decomposed = s.lowercased().replacingOccurrences(of: "đ", with: "d").decomposedStringWithCanonicalMapping
        var out = ""
        for scalar in decomposed.unicodeScalars {
            if scalar.properties.generalCategory == .nonspacingMark { continue }
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "_" {
                out.unicodeScalars.append(scalar)
            } else if out.last != " " {
                out.append(" ")
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Joins place lists, dropping a place already listed under the same name within 150 m.
    static func merge(_ lists: [[Place]], limit: Int = 10) -> [Place] {
        var out: [Place] = []
        for place in lists.joined() {
            let key = fold(place.name)
            let here = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
            let dup = out.contains { other in
                fold(other.name) == key
                    && CLLocation(latitude: other.coordinate.latitude, longitude: other.coordinate.longitude).distance(from: here) < 150
            }
            if !dup { out.append(place) }
            if out.count == limit { break }
        }
        return out
    }
}
