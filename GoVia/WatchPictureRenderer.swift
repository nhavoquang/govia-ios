import CoreLocation
import UIKit

/// Draws one big map picture for the watch ("Ảnh lớn" mode): direction of travel up, street names along the roads and
/// the route on top. CoreGraphics only, from OpenFreeMap vector data, so it also works while the phone is locked.
enum WatchPictureRenderer {
    struct Output {
        /// Packed pixels, one item per message, and the colours (0xRRGGBB) they refer to.
        let stream: [Data]
        let palette: [Int]
        /// Size on the watch, in screen pixels.
        let width: Int
        let height: Int
        /// False when some street data was missing.
        let complete: Bool
        var byteCount: Int { stream.reduce(0) { $0 + $1.count } }
    }

    /// At 2 a picture took 4 to 6 s to arrive, and after a few of them the watch had no memory left to show the next.
    static let fullScale = 3

    private struct Road { let cls: Int; let name: String; let pts: [CGPoint] }

    private struct Palette {
        let land, water, green, minor, major, text, halo, route, routeEdge, passed: UIColor
        let hasGreen: Bool
        /// Every colour once, as 0xRRGGBB.
        let all: [Int]
        init(_ style: WatchSettings.HDMapStyle) {
            var seen: [Int] = []
            func c(_ hex: Int) -> UIColor {
                if !seen.contains(hex) { seen.append(hex) }
                return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                               blue: CGFloat(hex & 255) / 255, alpha: 1)
            }
            let light = style.isLight, modern = style != .darkSimple && style != .lightSimple
            land = light ? c(0xEAE6DE) : c(0x1B1D23)
            water = light ? c(0xA5CCEB) : c(0x0A1830)
            green = light ? c(0xCFE6C4) : c(0x1C2F24)
            minor = light ? c(0xFFFFFF) : c(0x5C606B)
            major = modern ? c(0xE2A33F) : (light ? c(0xC9C2B4) : c(0x8A8F9B))
            text = light ? c(0x20242C) : c(0xFFFFFF)
            halo = light ? c(0xFFFFFF) : c(0x101217)
            route = c(0x1E7BFF)
            routeEdge = light ? c(0x0B4FB3) : c(0xFFFFFF)
            // Also the colour of the dots the watch draws behind its arrow (navpic.css).
            passed = c(0x9AA3AF)
            hasGreen = modern
            all = seen
        }
    }

    /// - Parameter metersPerPixel: metres per *screen* pixel. `width` and `height` are screen pixels too.
    /// - Parameter scale: the picture has 1/`scale` of the screen's pixels and the watch enlarges it. `fullScale` is the
    ///   normal picture.
    /// - Parameter passed: the part of the route already travelled, drawn grey under the rest.
    /// - Parameter wait: how long to wait for street data. With `partial` the picture is then drawn with what is there.
    static func render(center: CLLocationCoordinate2D, headingDeg: Double, metersPerPixel: Double,
                       width: Int, height: Int, style: WatchSettings.HDMapStyle,
                       route: [CLLocationCoordinate2D], passed: [CLLocationCoordinate2D] = [],
                       scale: Int = fullScale, wait: Double = 10, partial: Bool = false) async -> Output? {
        // Even numbers of pixels: the watch holds the picture as 2x2 equal pieces.
        let w = (width / scale + 1) / 2 * 2, h = (height / scale + 1) / 2 * 2
        let mpp = metersPerPixel * Double(scale)
        let halfDiagonalM = hypot(Double(w), Double(h)) / 2 * mpp
        let area = await RoadsService.areaFeatures(center: center, halfMeters: halfDiagonalM + 30, wait: wait)
        guard area.complete || partial else { return nil }
        let map = area.map

        let unit = CGFloat(1) / CGFloat(scale)
        let colors = Palette(style)
        let size = CGSize(width: w, height: h)
        let m = WatchTileGrid.metersPerDegree
        let cosLat = cos(center.latitude * .pi / 180)
        let sinH = sin(headingDeg * .pi / 180), cosH = cos(headingDeg * .pi / 180)
        func project(_ c: CLLocationCoordinate2D) -> CGPoint {
            let e = (c.longitude - center.longitude) * cosLat * m / mpp
            let n = (c.latitude - center.latitude) * m / mpp
            return CGPoint(x: Double(w) / 2 + e * cosH - n * sinH, y: Double(h) / 2 - (e * sinH + n * cosH))
        }
        let visible = CGRect(origin: .zero, size: size).insetBy(dx: -10, dy: -10)
        func path(_ pts: [CGPoint], closed: Bool) -> CGPath? {
            guard pts.count >= 2 else { return nil }
            let p = CGMutablePath()
            p.addLines(between: pts)
            if closed { p.closeSubpath() }
            return p.boundingBox.insetBy(dx: -1, dy: -1).intersects(visible) ? p : nil
        }
        // No service roads and alleys: the route itself is drawn whatever it is, and the small streets around made the
        // picture about a quarter bigger (more messages, longer to unpack on the watch) for little use while riding.
        let roads: [Road] = map.roads.compactMap {
            $0.cls < 1 ? nil : Road(cls: min($0.cls, 3), name: $0.name ?? "", pts: $0.points.map(project))
        }
        // Only the segments of a long route that pass near the picture.
        let nearby = visible.insetBy(dx: -CGFloat(w), dy: -CGFloat(h))
        func parts(_ line: [CLLocationCoordinate2D]) -> [[CGPoint]] {
            var out: [[CGPoint]] = []
            var joined = false
            for i in 1..<max(line.count, 1) {
                let a = project(line[i - 1]), b = project(line[i])
                guard clip(a, b, nearby) != nil else { joined = false; continue }
                if joined { out[out.count - 1].append(b) } else { out.append([a, b]) }
                joined = true
            }
            return out
        }
        let routeParts = parts(route), passedParts = parts(passed)

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        fmt.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let cg = ctx.cgContext
            // Hard edges: the picture is cut down to a few colours anyway, and soft edges turned into stray pixels of
            // other colours there, which pack badly (about a quarter more bytes). Names keep theirs.
            cg.setShouldAntialias(false)
            cg.setFillColor(colors.land.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            if colors.hasGreen {
                cg.setFillColor(colors.green.cgColor)
                for a in map.green { if let p = path(a.points.map(project), closed: true) { cg.addPath(p); cg.fillPath() } }
            }
            cg.setFillColor(colors.water.cgColor)
            for a in map.water { if let p = path(a.points.map(project), closed: true) { cg.addPath(p); cg.fillPath() } }

            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            let widths: [CGFloat] = [4, 7, 11, 15]
            for cls in 0...3 {
                cg.setStrokeColor((cls >= 2 ? colors.major : colors.minor).cgColor)
                // Thinner than a pixel and with hard edges, small streets would break up.
                cg.setLineWidth(max(1.5, widths[cls] * unit))
                for r in roads where r.cls == cls {
                    if let p = path(r.pts, closed: false) { cg.addPath(p); cg.strokePath() }
                }
            }
            func strokeRoute(_ lines: [[CGPoint]], _ color: UIColor, _ lineWidth: CGFloat) {
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(lineWidth * unit)
                for part in lines { if let p = path(part, closed: false) { cg.addPath(p); cg.strokePath() } }
            }
            strokeRoute(passedParts, colors.passed, 15)
            strokeRoute(routeParts, colors.routeEdge, 15)
            strokeRoute(routeParts, colors.route, 10)
            cg.setShouldAntialias(true)
            drawNames(cg, roads: roads, size: size, unit: unit, colors: colors)
        }
        guard let pixels = paletteNumbers(image, width: w, height: h, palette: colors.all) else { return nil }
        return Output(stream: WatchPicturePacker.pack(pixels, width: w, height: h), palette: colors.all,
                      width: w * scale, height: h * scale, complete: area.complete)
    }

    // MARK: - Street names

    private struct Place {
        let name: String
        let cls: Int
        let mid: CGPoint
        let angle: CGFloat
        let length: CGFloat
        let text: CGSize
    }

    private static func drawNames(_ cg: CGContext, roads: [Road], size: CGSize, unit: CGFloat, colors: Palette) {
        let font = UIFont.systemFont(ofSize: 9, weight: .semibold)
        let fill: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colors.text]
        // A negative stroke width fills and strokes: the outline behind the name.
        let halo: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colors.halo,
                                                   .strokeColor: colors.halo, .strokeWidth: -28]
        let area = CGRect(origin: .zero, size: size).insetBy(dx: 8 * unit, dy: 8 * unit)
        var places: [Place] = []
        var sizes: [String: CGSize] = [:]
        for r in roads where !r.name.isEmpty {
            let text = sizes[r.name] ?? (r.name as NSString).size(withAttributes: fill)
            sizes[r.name] = text
            if let run = longestStraightRun(r.pts, in: area), run.length >= text.width + 6 * unit {
                places.append(Place(name: r.name, cls: r.cls, mid: run.mid, angle: run.angle, length: run.length, text: text))
            }
        }
        // Bigger roads first, then the ones with most room.
        places.sort { $0.cls != $1.cls ? $0.cls > $1.cls : $0.length > $1.length }

        var taken: [(c: CGPoint, r: CGFloat)] = []
        var used: [String: [CGPoint]] = [:]
        var drawn = 0
        for p in places where drawn < 10 {
            if let same = used[p.name], same.contains(where: { hypot($0.x - p.mid.x, $0.y - p.mid.y) < 320 * unit }) { continue }
            // The text as a row of circles: cheap to test against other rotated texts.
            let r = p.text.height / 2, dx = cos(p.angle), dy = sin(p.angle)
            let n = max(1, Int((p.text.width / r).rounded(.up)))
            var circles: [CGPoint] = []
            for i in 0...n {
                let t = (CGFloat(i) / CGFloat(n) - 0.5) * (p.text.width - r)
                circles.append(CGPoint(x: p.mid.x + dx * t, y: p.mid.y + dy * t))
            }
            let blocked = circles.contains { c in
                taken.contains { hypot($0.c.x - c.x, $0.c.y - c.y) < $0.r + r }
            }
            if blocked { continue }
            for c in circles { taken.append((c: c, r: r)) }
            used[p.name, default: []].append(p.mid)
            drawn += 1
            cg.saveGState()
            cg.translateBy(x: p.mid.x, y: p.mid.y)
            cg.rotate(by: p.angle)
            let at = CGPoint(x: -p.text.width / 2, y: -p.text.height / 2)
            (p.name as NSString).draw(at: at, withAttributes: halo)
            (p.name as NSString).draw(at: at, withAttributes: fill)
            cg.restoreGState()
        }
    }

    /// The longest nearly straight part of a road inside `area`; the angle keeps the text upright.
    private static func longestStraightRun(_ pts: [CGPoint], in area: CGRect) -> (mid: CGPoint, angle: CGFloat, length: CGFloat)? {
        var best: (a: CGPoint, b: CGPoint, length: CGFloat)?
        var start: CGPoint?
        var end = CGPoint.zero
        var dir: CGFloat = 0
        func close() {
            guard let s = start else { return }
            let l = hypot(end.x - s.x, end.y - s.y)
            if l > (best?.length ?? 0) { best = (a: s, b: end, length: l) }
            start = nil
        }
        for i in 1..<max(pts.count, 1) {
            guard let seg = clip(pts[i - 1], pts[i], area) else { close(); continue }
            let d = atan2(seg.1.y - seg.0.y, seg.1.x - seg.0.x)
            if start != nil {
                let turn = abs(atan2(sin(d - dir), cos(d - dir)))
                if turn > 0.28 || hypot(seg.0.x - end.x, seg.0.y - end.y) > 1 { close() }
            }
            if start == nil { start = seg.0; dir = d }
            end = seg.1
        }
        close()
        guard let b = best, b.length > 1 else { return nil }
        var angle = atan2(b.b.y - b.a.y, b.b.x - b.a.x)
        if angle > .pi / 2 { angle -= .pi } else if angle <= -.pi / 2 { angle += .pi }
        return (mid: CGPoint(x: (b.a.x + b.b.x) / 2, y: (b.a.y + b.b.y) / 2), angle: angle, length: b.length)
    }

    /// The part of a segment inside `r` (Liang-Barsky).
    private static func clip(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> (CGPoint, CGPoint)? {
        var t0: CGFloat = 0, t1: CGFloat = 1
        let dx = b.x - a.x, dy = b.y - a.y
        let sides: [(CGFloat, CGFloat)] = [(-dx, a.x - r.minX), (dx, r.maxX - a.x), (-dy, a.y - r.minY), (dy, r.maxY - a.y)]
        for (p, q) in sides {
            if p == 0 {
                if q < 0 { return nil }
                continue
            }
            let t = q / p
            if p < 0 {
                if t > t1 { return nil }
                t0 = max(t0, t)
            } else {
                if t < t0 { return nil }
                t1 = min(t1, t)
            }
        }
        guard t1 > t0 else { return nil }
        return (CGPoint(x: a.x + t0 * dx, y: a.y + t0 * dy), CGPoint(x: a.x + t1 * dx, y: a.y + t1 * dy))
    }

    // MARK: - Pixels

    /// The number of the nearest palette colour for every pixel, row by row.
    private static func paletteNumbers(_ image: UIImage, width w: Int, height h: Int, palette: [Int]) -> [UInt8]? {
        guard let cgImage = image.cgImage else { return nil }
        let count = w * h * 4
        let px = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        px.initialize(repeating: 0, count: count)
        defer { px.deallocate() }
        guard let ctx = CGContext(data: px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        var known: [Int: UInt8] = [:]
        return (0..<(w * h)).map { i in
            let r = Int(px[i * 4]), g = Int(px[i * 4 + 1]), b = Int(px[i * 4 + 2])
            let key = r << 16 | g << 8 | b
            if let k = known[key] { return k }
            var best = 0, bestD = Int.max
            for (k, c) in palette.enumerated() {
                let dr = r - (c >> 16), dg = g - (c >> 8 & 255), db = b - (c & 255)
                let d = dr * dr + dg * dg + db * db
                if d < bestD { bestD = d; best = k }
            }
            known[key] = UInt8(best)
            return UInt8(best)
        }
    }
}
