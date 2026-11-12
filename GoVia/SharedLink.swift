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
        /// No coordinates in the link: try these queries in order, preferring hits near `near`.
        case search(queries: [String], near: CLLocationCoordinate2D?)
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
            return .place(name: L("Điểm đã chia sẻ", "Shared place"), coordinate: pair)
        }

        guard let url = firstURL(in: text) else {
            return textLines.isEmpty ? nil : .search(queries: queries(name: sharedName, lines: textLines, extra: nil), near: nil)
        }

        let fetched = await follow(url)
        let candidates = [url] + fetched.urls
        var name = sharedName
        var viewport: CLLocationCoordinate2D?
        var placeViewport: CLLocationCoordinate2D?
        var query: String?
        var pinned: CLLocationCoordinate2D?
        for candidate in candidates.reversed() {
            let parsed = parse(candidate)
            if name.isEmpty, let n = parsed.name { name = n }
            if pinned == nil { pinned = parsed.place }
            if viewport == nil { viewport = parsed.viewport }
            // A /maps/place/ link is centred on the place itself.
            if placeViewport == nil, parsed.name != nil { placeViewport = parsed.viewport }
            if query == nil { query = parsed.query }
        }

        // Google sometimes answers with a page instead of a redirect: read coordinates from it.
        if pinned == nil && placeViewport == nil, let body = fetched.body {
            let page = parse(body: body)
            pinned = page.place
            if viewport == nil { viewport = page.viewport }
            if name.isEmpty, let n = page.name { name = n }
        }

        let label = name.isEmpty ? L("Điểm đã chia sẻ", "Shared place") : name
        if let pinned { return .place(name: label, coordinate: pinned) }
        if let placeViewport { return .place(name: label, coordinate: placeViewport) }

        let list = queries(name: name, lines: textLines, extra: query)
        if !list.isEmpty { return .search(queries: list, near: viewport) }
        if let viewport { return .place(name: label, coordinate: viewport) }
        return nil
    }

    /// Short queries first: Photon and Nominatim handle "name" far better than "name, full address".
    /// Google Maps often shares "Name, 12 Street, Ward, City 550000" on ONE line, so split on commas.
    static func queries(name: String, lines: [String], extra: String?) -> [String] {
        var parts: [String] = []
        for line in lines + (extra.map { [$0] } ?? []) {
            for raw in line.components(separatedBy: ",") {
                let part = cleanPart(raw)
                if !part.isEmpty && !parts.contains(part) { parts.append(part) }
            }
        }
        if parts.isEmpty, !name.isEmpty { parts = [cleanPart(name)] }
        guard let placeName = parts.first else { return [] }
        let address = Array(parts.dropFirst())
        let city = address.last

        var out: [String] = []
        func add(_ q: String?) {
            guard let q, !q.isEmpty, !out.contains(q) else { return }
            out.append(q)
        }
        add(placeName)
        if let city { add(placeName + ", " + city) }
        if !address.isEmpty { add(address.joined(separator: ", ")) }
        // Street without house number, e.g. "Trần Văn Trứ, Đà Nẵng".
        if let street = address.first.map(stripHouseNumber), let city, street != city {
            add(street + ", " + city)
        }
        return out
    }

    /// Drops postcodes ("Đà Nẵng 550000" → "Đà Nẵng") and the country name.
    private static func cleanPart(_ raw: String) -> String {
        var words = raw.trimmingCharacters(in: .whitespaces).components(separatedBy: " ").filter { !$0.isEmpty }
        while let last = words.last, last.count >= 5, last.allSatisfy(\.isNumber) { words.removeLast() }
        let part = words.joined(separator: " ")
        let lower = part.lowercased()
        if lower == "việt nam" || lower == "vietnam" || lower == "viet nam" { return "" }
        return part
    }

    /// "62-63 Trần Văn Trứ" → "Trần Văn Trứ".
    private static func stripHouseNumber(_ part: String) -> String {
        var words = part.components(separatedBy: " ")
        while let first = words.first, first.first?.isNumber == true { words.removeFirst() }
        return words.joined(separator: " ")
    }

    /// Reads coordinates from a Google Maps HTML page.
    static func parse(body: String) -> Parsed {
        var result = Parsed()
        let text = body.replacingOccurrences(of: "%2C", with: ",").replacingOccurrences(of: "\\u0026", with: "&")
        // The preview image (og:image staticmap) is centred on the place; it comes first in the page.
        if let m = match(#"center=(-?\d+\.\d+),(-?\d+\.\d+)"#, in: text) {
            result.place = coordinate(m[0], m[1])
        }
        if result.place == nil, let m = match(#"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#, in: text) {
            result.place = coordinate(m[0], m[1])
        }
        if let m = match(#"@(-?\d+\.\d+),(-?\d+\.\d+)"#, in: text) {
            result.viewport = coordinate(m[0], m[1])
        }
        if let m = match(#"<meta content="([^"]+)" itemprop="name""#, in: text) ?? match(#"property="og:title" content="([^"]+)""#, in: text) {
            let n = m[0].components(separatedBy: " · ").first ?? m[0]
            if !n.isEmpty && n != "Google Maps" { result.name = n }
        }
        return result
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

    /// Follows short links (maps.app.goo.gl); returns every URL on the way and the final page.
    private static func follow(_ url: URL) async -> (urls: [URL], body: String?) {
        let host = url.host?.lowercased() ?? ""
        guard host.contains("goo.gl") || host.contains("g.co") || host.contains("google.") || host.contains("maps.apple") else {
            return ([], nil)
        }
        let recorder = RedirectRecorder()
        let session = URLSession(configuration: .ephemeral, delegate: recorder, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("vi,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        var urls: [URL] = []
        var body: String?
        if let (data, response) = try? await session.data(for: request) {
            urls = recorder.urls
            if let final = response.url, !urls.contains(final) { urls.append(final) }
            body = String(data: data.prefix(600_000), encoding: .utf8)
        } else {
            urls = recorder.urls
        }
        return (urls, body)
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
