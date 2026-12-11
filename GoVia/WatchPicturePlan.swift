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
        static let forwardRoom = 150.0
        /// ... and this far back.
        static let backRoom = 30.0
        /// The watch arrow sits at 58 % of the screen height.
        static let arrowAt = 0.58

        init(screenWidth: Int, screenHeight: Int, visibleHeightM: Double) {
            width = screenWidth + Int(2 * Self.sideMargin)
            height = screenHeight + Int(Self.forwardRoom + Self.backRoom)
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
    private(set) var last: Picture?
    private(set) var beforeLast: Picture?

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

    /// The picture to send now, or nil when the watch already holds the one in use and the one after it.
    /// - Parameter transferS: how long one picture takes to reach the watch.
    mutating func next(traveled s: Double, speed: Double, transferS: Double) -> Picture? {
        // Went back a long way (for example a restarted trip): start again.
        if let first = beforeLast ?? last, s < first.start - 60 { last = nil; beforeLast = nil }
        if let last, s < last.start || last.end >= total - 1 { return nil }
        let arrival = s + max(0, speed) * transferS
        var pic = picture(from: max(0, min(last?.end ?? s, total)))
        // Skip stretches the rider will have left before their picture arrives.
        while pic.end < arrival, pic.end < total - 1 { pic = picture(from: pic.end) }
        beforeLast = last
        last = pic
        return pic
    }

    /// The last picture did not arrive: plan it again.
    mutating func undo() { last = beforeLast; beforeLast = nil }
}
