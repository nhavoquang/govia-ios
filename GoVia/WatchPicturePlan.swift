import Foundation

/// Decides which big map pictures the watch needs and when ("Ảnh lớn" mode), in metres on a local plane
/// (x east, y north). Foundation only, so it can be compiled and tested without the iOS SDK.
///
/// The route is cut into stretches. One picture covers one stretch: it is drawn with the direction of travel up, and is
/// larger than the screen so the watch can slide it. A stretch ends where the rider would reach the picture's margin or
/// where the road turns, so the picture for the road after a turn is sent while the rider is still before the turn.
struct WatchPicturePlan {
    struct Point { var x: Double; var y: Double }

    /// Sizes in screen pixels.
    struct Geometry {
        let width: Int
        let height: Int
        let metersPerPixel: Double
        /// Distance from the rider to the picture centre at the start of a stretch.
        let centerAhead: Double

        static let sideMargin = 76.0
        /// The picture can slide this far forward ...
        static let forwardRoom = 190.0
        /// ... and this far back.
        static let backRoom = 30.0
        /// The watch arrow sits at 58 % of the screen height.
        static let arrowAt = 0.58

        init(screenWidth: Int, screenHeight: Int, visibleHeightM: Double) {
            // Multiples of 12, so the 2x2 pieces have whole pixels at every scale the renderer uses.
            width = (screenWidth + Int(2 * Self.sideMargin) + 6) / 12 * 12
            height = (screenHeight + Int(Self.forwardRoom + Self.backRoom) + 6) / 12 * 12
            metersPerPixel = visibleHeightM / Double(screenHeight)
            let riderY = Double(screenHeight) * Self.arrowAt + Self.forwardRoom
            centerAhead = riderY - Double(height) / 2
        }
    }

    struct Picture {
        /// Metres along the route where this picture takes over, and where the next one does.
        let start: Double
        let end: Double
        let center: Point
        let headingDeg: Double
    }

    let line: [Point]
    /// Metres along the route at each point, in the same measure as the position packets.
    let cum: [Double]
    let geometry: Geometry
    /// What the watch holds or is about to get: the picture in use, then those for the road ahead.
    private(set) var sent: [Picture] = []
    /// How many pictures the watch holds for the road ahead of the one in use.
    static let ahead = 2
    /// True when the picture `next` returned last starts a new series.
    var isFirst: Bool { sent.count == 1 }

    /// Below this the picture's heading still fits (the watch turns the picture by the difference).
    private static let turnDeg = 35.0
    private static let chordM = 30.0

    init?(line: [Point], cum: [Double], geometry: Geometry) {
        guard line.count >= 2, line.count == cum.count, (cum.last ?? 0) > 1 else { return nil }
        self.line = line
        self.cum = cum
        self.geometry = geometry
    }

    var total: Double { cum[cum.count - 1] }

    func point(at s: Double) -> Point {
        var lo = 0, hi = cum.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if cum[mid] <= s { lo = mid } else { hi = mid }
        }
        let d = cum[hi] - cum[lo]
        let t = d > 0 ? min(max((s - cum[lo]) / d, 0), 1) : 0
        return Point(x: line[lo].x + (line[hi].x - line[lo].x) * t, y: line[lo].y + (line[hi].y - line[lo].y) * t)
    }

    /// Direction of the road over the next 30 m, in degrees clockwise from north.
    func heading(at s: Double) -> Double {
        let from = min(s, max(0, total - Self.chordM))
        let a = point(at: from), b = point(at: min(from + Self.chordM, total))
        let deg = atan2(b.x - a.x, b.y - a.y) * 180 / .pi
        return deg < 0 ? deg + 360 : deg
    }

    static func difference(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }

    func picture(from start: Double) -> Picture {
        let h = heading(at: start), rad = h * .pi / 180, mpp = geometry.metersPerPixel
        let p0 = point(at: start)
        let step = 4.0
        var s = start
        while s < total {
            s = min(s + step, total)
            let p = point(at: s), dx = p.x - p0.x, dy = p.y - p0.y
            let forward = dx * sin(rad) + dy * cos(rad), side = abs(dx * cos(rad) - dy * sin(rad))
            // Leave a little room for the rider's own offset from the route line.
            if forward > (Geometry.forwardRoom - 15) * mpp || side > (Geometry.sideMargin - 16) * mpp { break }
            if s - start >= 20, Self.difference(heading(at: s), h) > Self.turnDeg {
                // Move on to where the new direction has settled, so the next picture is drawn with it.
                let limit = min(s + 36, total)
                while s < limit, Self.difference(heading(at: s), heading(at: min(s + step, total))) > 4 { s = min(s + step, total) }
                break
            }
        }
        let ahead = geometry.centerAhead * mpp
        return Picture(start: start, end: s, center: Point(x: p0.x + sin(rad) * ahead, y: p0.y + cos(rad) * ahead), headingDeg: h)
    }

    /// The picture to send now, or nil when the watch already holds enough.
    /// - Parameter transferS: how long one picture takes to reach the watch.
    mutating func next(traveled s: Double, speed: Double, transferS: Double) -> Picture? {
        // Went back a long way (for example a restarted trip): start again.
        if let first = sent.first, s < first.start - 60 { sent = [] }
        while sent.count > 1, sent[1].start <= s { sent.removeFirst() }
        if let last = sent.last, last.end >= total - 1 { return nil }
        if sent.filter({ $0.start > s }).count >= Self.ahead { return nil }
        let arrival = s + max(0, speed) * transferS
        var pic = picture(from: max(0, min(sent.last?.end ?? s, total)))
        // Skip stretches the rider will have left before their picture arrives.
        while pic.end < arrival, pic.end < total - 1 { pic = picture(from: pic.end) }
        sent.append(pic)
        return pic
    }

    /// The last picture did not arrive: plan it again.
    mutating func undo() { if !sent.isEmpty { sent.removeLast() } }

    /// The place on the route closest to `p`, and how far away it is.
    func nearest(to p: Point) -> (s: Double, distance: Double) {
        var best = (s: 0.0, distance: Double.infinity)
        for i in 1..<line.count {
            let a = line[i - 1], dx = line[i].x - a.x, dy = line[i].y - a.y, l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l2, 0), 1) : 0
            let d = hypot(p.x - a.x - dx * t, p.y - a.y - dy * t)
            if d < best.distance { best = (s: cum[i - 1] + (cum[i] - cum[i - 1]) * t, distance: d) }
        }
        return best
    }
}
