import CoreLocation
import UIKit

/// Draws one big map picture for the watch ("Ảnh lớn" mode): direction of travel up, street names along the roads and
/// the route on top. CoreGraphics only, from OpenFreeMap vector data, so it also works while the phone is locked.
enum WatchPictureRenderer {
    /// How the picture is written to the file. Which of these a watch can show depends on its firmware.
    struct Format {
        let label: String
        let ext: String
        /// The picture has 1/`scale` of the screen's pixels and the watch enlarges it.
        let scale: Int
    }
    static let formats: [Format] = [
        Format(label: "JPG", ext: "jpg", scale: 1),
        Format(label: "PNG", ext: "png", scale: 1),
        Format(label: "JPG 1/2", ext: "jpg", scale: 2),
        Format(label: "BIN 1/2", ext: "bin", scale: 2),
    ]
    static func format(_ i: Int) -> Format { formats[min(max(i, 0), formats.count - 1)] }

    struct Output {
        let data: Data
        /// Size in the picture's own pixels.
        let width: Int
        let height: Int
    }

    private struct Road { let cls: Int; let name: String; let pts: [CGPoint] }

    private struct Palette {
        let land, water, green, minor, major, text, halo, route, routeEdge: UIColor
        let hasGreen: Bool
        init(_ style: WatchSettings.HDMapStyle) {
            func c(_ hex: Int) -> UIColor {
                UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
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
            hasGreen = modern
        }
    }

    /// - Parameter metersPerPixel: metres per *screen* pixel. `width` and `height` are screen pixels too.
    static func render(center: CLLocationCoordinate2D, headingDeg: Double, metersPerPixel: Double,
                       width: Int, height: Int, format: Format, style: WatchSettings.HDMapStyle,
                       route: [CLLocationCoordinate2D]) async -> Output? {
        let w = width / format.scale, h = height / format.scale
        let mpp = metersPerPixel * Double(format.scale)
        let halfDiagonalM = hypot(Double(w), Double(h)) / 2 * mpp
        guard let map = await RoadsService.areaFeatures(center: center, halfMeters: halfDiagonalM + 30) else { return nil }

        let unit = CGFloat(1) / CGFloat(format.scale)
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
        let roads: [Road] = map.roads.map {
            Road(cls: min(max($0.cls, 0), 3), name: $0.name ?? "", pts: $0.points.map(project))
        }
        // Only the segments of a long route that pass near the picture.
        var routeParts: [[CGPoint]] = []
        let nearby = visible.insetBy(dx: -CGFloat(w), dy: -CGFloat(h))
        var joined = false
        for i in 1..<max(route.count, 1) {
            let a = project(route[i - 1]), b = project(route[i])
            guard clip(a, b, nearby) != nil else { joined = false; continue }
            if joined { routeParts[routeParts.count - 1].append(b) } else { routeParts.append([a, b]) }
            joined = true
        }

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        fmt.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let cg = ctx.cgContext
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
                cg.setLineWidth(widths[cls] * unit)
                for r in roads where r.cls == cls {
                    if let p = path(r.pts, closed: false) { cg.addPath(p); cg.strokePath() }
                }
            }
            func strokeRoute(_ color: UIColor, _ lineWidth: CGFloat) {
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(lineWidth * unit)
                for part in routeParts { if let p = path(part, closed: false) { cg.addPath(p); cg.strokePath() } }
            }
            strokeRoute(colors.routeEdge, 15)
            strokeRoute(colors.route, 10)
            drawNames(cg, roads: roads, size: size, unit: unit, colors: colors)
        }
        guard let data = encode(image, format: format, width: w, height: h) else { return nil }
        return Output(data: data, width: w, height: h)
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
        let font = UIFont.systemFont(ofSize: unit == 1 ? 21 : 12, weight: .semibold)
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
        for p in places where drawn < 14 {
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

    // MARK: - File formats

    private static func encode(_ image: UIImage, format: Format, width w: Int, height h: Int) -> Data? {
        if format.ext == "jpg" { return image.jpegData(compressionQuality: format.scale == 1 ? 0.6 : 0.75) }
        guard let cgImage = image.cgImage else { return nil }
        let count = w * h * 4
        let px = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        px.initialize(repeating: 0, count: count)
        defer { px.deallocate() }
        guard let ctx = CGContext(data: px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        if format.ext == "png" {
            // 16 levels per channel: looks the same and makes a much smaller file.
            for i in 0..<count { px[i] = (px[i] & 0xF0) | (px[i] >> 4) }
            return ctx.makeImage().flatMap { UIImage(cgImage: $0).pngData() }
        }
        // LiteOS raw picture: colour mode 3 = RGB565, version 1, width, height, then the pixels, little endian.
        var out = Data([3, 1, 0, 0, UInt8(w & 255), UInt8(w >> 8), UInt8(h & 255), UInt8(h >> 8)])
        out.reserveCapacity(8 + w * h * 2)
        for i in 0..<(w * h) {
            let r = UInt16(px[i * 4]) >> 3, g = UInt16(px[i * 4 + 1]) >> 2, b = UInt16(px[i * 4 + 2]) >> 3
            let v: UInt16 = (r << 11) | (g << 5) | b
            out.append(UInt8(v & 255))
            out.append(UInt8(v >> 8))
        }
        return out
    }
}
