import CoreLocation
import Foundation

/// Turns what Google Maps (or Apple Maps) shares into a destination.
///
/// Google Maps on iPhone shares text such as
/// "Hồ Hoàn Kiếm\nHàng Trống, Hoàn Kiếm, Hà Nội\nhttps://maps.app.goo.gl/AbCd"
/// The short link redirects to a long URL that usually carries coordinates:
///   .../maps/place/Name/@21.02,105.85,17z/data=...!3d21.0287!4d105.8522
///   .../maps?q=21.0287,105.8522
/// No Google API is called; the link is only followed to read its address.
enum SharedLink {
    enum Result {
        case place(name: String, coordinate: CLLocationCoordinate2D)
        case search(String)
    }

    /// True when the text looks like a shared map link or plain coordinates.
    static func looksShared(_ text: String) -> Bool {
        firstURL(in: text) != nil || coordinatePair(text) != nil
    }

    static func resolve(_ text: String) async -> Result? {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let textLines = lines.filter { !$0.lowercased().contains("http") }
        let sharedName = textLines.first ?? ""

        if let pair = coordinatePair(text), firstURL(in: text) == nil {
            return .place(name: "Điểm đã chia sẻ", coordinate: pair)
        }

        guard let url = firstURL(in: text) else {
            return sharedName.isEmpty ? nil : .search(textLines.joined(separator: ", "))
        }

        var candidates = [url]
        candidates += await followRedirects(url)

        var bestName = sharedName
        var viewport: CLLocationCoordinate2D?
        var query: String?
        for candidate in candidates.reversed() {
            let parsed = parse(candidate)
            if bestName.isEmpty, let name = parsed.name { bestName = name }
            if let place = parsed.place {
                return .place(name: bestName.isEmpty ? "Điểm đã chia sẻ" : bestName, coordinate: place)
            }
            if viewport == nil { viewport = parsed.viewport }
            if query == nil { query = parsed.query }
        }

        // A place name or address without coordinates: search it in OpenStreetMap.
        if !textLines.isEmpty { return .search(textLines.joined(separator: ", ")) }
        if let query { return .search(query) }
        if !bestName.isEmpty { return .search(bestName) }
        if let viewport { return .place(name: "Điểm đã chia sẻ", coordinate: viewport) }
        return nil
    }

    // MARK: Parsing

    struct Parsed {
        var place: CLLocationCoordinate2D?
        var viewport: CLLocationCoordinate2D?
        var name: String?
        var query: String?
    }

    static func parse(_ url: URL) -> Parsed {
        var result = Parsed()
        let raw = url.absoluteString
        let decoded = raw.removingPercentEncoding ?? raw

        // Exact place pin: !3dLAT!4dLON
        if let m = match(#"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#, in: decoded),
           let c = coordinate(m[0], m[1]) {
            result.place = c
        }
        // Map centre: @LAT,LON
        if let m = match(#"@(-?\d+\.\d+),(-?\d+\.\d+)"#, in: decoded) {
            result.viewport = coordinate(m[0], m[1])
        }
        // Place name in the path: /maps/place/NAME/
        if let m = match(#"/place/([^/@?]+)"#, in: raw) {
            let name = (m[0].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? m[0])
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { result.name = name }
        }
        // Query parameters used by Google Maps and Apple Maps.
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for key in ["q", "query", "destination", "daddr", "ll", "sll", "center"] {
            guard let value = items.first(where: { $0.name == key })?.value,
                  !value.isEmpty else { continue }
            let text = value.replacingOccurrences(of: "+", with: " ")
            if result.place == nil, let pair = coordinatePair(text) {
                result.place = pair
            } else if result.query == nil, coordinatePair(text) == nil, key != "ll", key != "sll", key != "center" {
                result.query = text
            }
        }
        if result.name == nil, let n = items.first(where: { $0.name == "name" })?.value, !n.isEmpty {
            result.name = n
        }
        return result
    }

    static func firstURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).compactMap { $0.url }
            .first { $0.scheme == "http" || $0.scheme == "https" }
    }

    /// "21.0287, 105.8522" → coordinate.
    static func coordinatePair(_ text: String) -> CLLocationCoordinate2D? {
        guard let m = match(#"^\s*(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)\s*$"#, in: text) else { return nil }
        return coordinate(m[0], m[1])
    }

    private static func coordinate(_ lat: String, _ lon: String) -> CLLocationCoordinate2D? {
        guard let la = Double(lat), let lo = Double(lon),
              abs(la) <= 90, abs(lo) <= 180, !(la == 0 && lo == 0) else { return nil }
        return CLLocationCoordinate2D(latitude: la, longitude: lo)
    }

    private static func match(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        var groups: [String] = []
        for i in 1..<m.numberOfRanges {
            guard let r = Range(m.range(at: i), in: text) else { return nil }
            groups.append(String(text[r]))
        }
        return groups
    }

    // MARK: Redirects

    /// Follows short links (maps.app.goo.gl) and returns every URL on the way.
    private static func followRedirects(_ url: URL) async -> [URL] {
        let host = url.host?.lowercased() ?? ""
        guard host.contains("goo.gl") || host.contains("g.co") || host.contains("google.") || host.contains("maps.apple") else {
            return []
        }
        let recorder = RedirectRecorder()
        let session = URLSession(configuration: .ephemeral, delegate: recorder, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        let final = try? await session.data(for: request).1.url
        var urls = recorder.urls
        if let final, !urls.contains(final) { urls.append(final) }
        return urls
    }

    private final class RedirectRecorder: NSObject, URLSessionTaskDelegate {
        private let lock = NSLock()
        private var stored: [URL] = []
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return stored }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            if let url = request.url {
                lock.lock(); stored.append(url); lock.unlock()
                // Stop once we have coordinates; no need to load Google's page.
                if SharedLink.parse(url).place != nil {
                    completionHandler(nil)
                    return
                }
            }
            completionHandler(request)
        }
    }
}
