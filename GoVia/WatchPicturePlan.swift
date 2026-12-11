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

        /// The very first picture: as sharp as the others but hardly larger than the part of the screen above the
        /// text panel, so it arrives in half the time. The full one follows.
        static func first(screenWidth: Int, screenHeight: Int, visibleHeightM: Double) -> Geometry {
            let ahead = Double(screenHeight) * arrowAt + 80, behind = 90.0
            return Geometry(width: (screenWidth + 24 + 6) / 12 * 12, height: Int(ahead + behind + 6) / 12 * 12,
                            metersPerPixel: visibleHeightM / Double(screenHeight), centerAhead: (ahead - behind) / 2)
        }

        private init(width: Int, height: Int, metersPerPixel: Double, centerAhead: Double) {
            self.width = width
            self.height = height
            self.metersPerPixel = metersPerPixel
            self.centerAhead = centerAhead
        }
    }

    struct Picture {
        /// Metres along the route where this picture takes over, and where the next one does.
        let start: Double
        let end: Double
        let center: Point
        let headingDeg: Double
        /// How far right of the middle of the picture the rider starts, in metres.
        let side: Double
    }

    let line: [Point]
    /// Metres along the route at each point, in the same measure as the position packets.
    let cum: [Double]
    let geometry: Geometry
    /// The angle the watch is worn at: pictures are drawn turned by it, so the road leads to the side instead of up.
    let tiltDeg: Double
    /// What the watch holds or is about to get: the picture in use, then those for the road ahead.
    private(set) var sent: [Picture] = []
    /// Where the picture in use starts, also when that picture got lost.
    private var base = 0.0
    /// How many pictures the watch holds for the road ahead of the one in use.
    static let ahead = 2
    /// True when the picture `next` returned last starts a new series.
    var isFirst: Bool { sent.count == 1 }

    /// Below this the picture's heading still fits (the watch turns the picture by the difference).
    private static let turnDeg = 35.0
    private static let chordM = 30.0

    init?(line: [Point], cum: [Double], geometry: Geometry, tiltDeg: Double = 0) {
        guard line.count >= 2, line.count == cum.count, (cum.last ?? 0) > 1 else { return nil }
        self.line = line
        self.cum = cum
        self.geometry = geometry
        self.tiltDeg = tiltDeg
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

    static func turned(_ deg: Double, by tilt: Double) -> Double {
        let d = (deg + tilt).truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }

    static func difference(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }

    func picture(from start: Double) -> Picture {
        let h = heading(at: start), up = Self.turned(h, by: tiltDeg), rad = up * .pi / 180, mpp = geometry.metersPerPixel
        // The road leads to one side of a turned picture: start near the other side, or it would soon run out.
        let room = Geometry.sideMargin - 16, sinTilt = sin(tiltDeg * .pi / 180), cosTilt = max(0.01, cos(tiltDeg * .pi / 180))
        let reach = min((Geometry.forwardRoom - 15) / cosTilt, 2 * room / max(0.01, abs(sinTilt)))
        let side = max(-room, min(room, sinTilt * reach / 2)) * mpp
        let p0 = point(at: start)
        let step = 4.0
        var s = start
        while s < total {
            s = min(s + step, total)
            let p = point(at: s), dx = p.x - p0.x, dy = p.y - p0.y
            let forward = dx * sin(rad) + dy * cos(rad), across = side + dx * cos(rad) - dy * sin(rad)
            // Leave a little room for the rider's own offset from the route line.
            if forward > (Geometry.forwardRoom - 15) * mpp || abs(across) > room * mpp || forward < -(Geometry.backRoom - 5) * mpp { break }
            if s - start >= 20, Self.difference(heading(at: s), h) > Self.turnDeg {
                // Move on to where the new direction has settled, so the next picture is drawn with it.
                let limit = min(s + 36, total)
                while s < limit, Self.difference(heading(at: s), heading(at: min(s + step, total))) > 4 { s = min(s + step, total) }
                break
            }
        }
        let ahead = geometry.centerAhead * mpp
        return Picture(start: start, end: s, center: Point(x: p0.x + sin(rad) * ahead - cos(rad) * side,
                                                           y: p0.y + cos(rad) * ahead + sin(rad) * side), headingDeg: up, side: side)
    }

    /// The picture to send now, or nil when the watch already holds enough.
    /// - Parameter transferS: how long one picture takes to reach the watch.
    mutating func next(traveled s: Double, speed: Double, transferS: Double) -> Picture? {
        // Went back a long way (for example a restarted trip): start again.
        if !sent.isEmpty, s < base - 60 { sent = [] }
        while sent.count > 1, sent[1].start <= s { sent.removeFirst() }
        if sent.isEmpty { base = s } else if let first = sent.first, first.start <= s { base = first.start }
        let arrival = s + max(0, speed) * transferS
        // The first stretch from the rider on that has no picture: after the last one, or where one got lost.
        var from = max(0, min(max(s, base), total))
        var pic: Picture
        repeat {
            for p in sent where p.start <= from + 2 && p.end > from { from = p.end }
            if from >= total - 1 { return nil }
            if sent.filter({ $0.start > s && $0.start < from }).count >= Self.ahead { return nil }
            pic = picture(from: from)
            from = pic.end
            // Skip stretches the rider will have left before their picture arrives.
        } while pic.end < arrival && pic.end < total - 1
        sent.insert(pic, at: sent.firstIndex { $0.start > pic.start } ?? sent.count)
        return pic
    }

    /// The picture that starts at `start` did not arrive: plan it again.
    mutating func drop(start: Double) { sent.removeAll { abs($0.start - start) < 0.01 } }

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

/// The road as the pictures show it: every point of the route, in metres from the route's origin. Positions are measured
/// along a slimmer line, which can lie several metres beside the road.
struct WatchPictureLine {
    typealias Point = WatchPicturePlan.Point
    let points: [Point]
    private let cum: [Double]

    init?(points: [Point]) {
        guard points.count >= 2 else { return nil }
        var cum = [0.0]
        for i in 1..<points.count { cum.append(cum[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)) }
        guard cum[cum.count - 1] > 1 else { return nil }
        self.points = points
        self.cum = cum
    }

    var total: Double { cum[cum.count - 1] }

    /// How far along this line `p` lies. A road can pass the same place twice, so only the part around `share`
    /// (0...1 of the way) counts.
    func locate(_ p: Point, share: Double) -> Double {
        let guess = share * total, slack = 80 + 0.03 * total
        var best = guess, bestScore = Double.infinity
        for i in 1..<points.count where cum[i] >= guess - slack && cum[i - 1] <= guess + slack {
            let a = points[i - 1], dx = points[i].x - a.x, dy = points[i].y - a.y, l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l2, 0), 1) : 0
            let along = cum[i - 1] + (cum[i] - cum[i - 1]) * t
            let score = hypot(p.x - a.x - dx * t, p.y - a.y - dy * t) + 0.02 * abs(along - guess)
            if score < bestScore { bestScore = score; best = along }
        }
        return best
    }

    /// The line from `a` to `b` metres along it.
    func slice(_ a: Double, _ b: Double) -> [(s: Double, p: Point)] {
        guard b > a else { return [] }
        func at(_ s: Double) -> Point {
            let i = max(1, cum.firstIndex { $0 >= s } ?? cum.count - 1)
            let d = cum[i] - cum[i - 1], t = d > 0 ? (s - cum[i - 1]) / d : 0
            return Point(x: points[i - 1].x + (points[i].x - points[i - 1].x) * t,
                         y: points[i - 1].y + (points[i].y - points[i - 1].y) * t)
        }
        var out = [(s: a, p: at(a))]
        for i in cum.indices where cum[i] > a && cum[i] < b { out.append((s: cum[i], p: points[i])) }
        out.append((s: b, p: at(b)))
        return out
    }

    /// The road in and around a picture for its `pic` message: [metres along the route, metres east and north of `center`, ...].
    /// With it the watch keeps its arrow, and the grey dots behind it, on the road that is drawn in the picture.
    func path(for picture: WatchPicturePlan.Picture, in plan: WatchPicturePlan, center: Point) -> [Int] {
        let from = max(0, picture.start - 130 * plan.geometry.metersPerPixel), to = min(plan.total, picture.end + 150)
        let a = locate(plan.point(at: from), share: from / plan.total), b = locate(plan.point(at: to), share: to / plan.total)
        guard b - a > 1, to - from > 1 else { return [] }
        let all = slice(a, b)
        // The message has room for about this many points.
        var kept = all, tolerance = 1.5
        repeat {
            kept = Self.simplified(all, tolerance)
            tolerance *= 1.5
        } while kept.count > 36
        var out: [Int] = []
        var last = Int.min
        for k in kept {
            let s = Int((from + (k.s - a) / (b - a) * (to - from)).rounded())
            guard s > last else { continue }
            last = s
            out += [s, Int((k.p.x - center.x).rounded()), Int((k.p.y - center.y).rounded())]
        }
        return out.count >= 6 ? out : []
    }

    private static func simplified(_ line: [(s: Double, p: Point)], _ tolerance: Double) -> [(s: Double, p: Point)] {
        var keep = [Bool](repeating: false, count: line.count)
        keep[0] = true
        keep[line.count - 1] = true
        var open = [(0, line.count - 1)]
        while let (i, j) = open.popLast() {
            guard j > i + 1 else { continue }
            let a = line[i].p, dx = line[j].p.x - a.x, dy = line[j].p.y - a.y, l2 = dx * dx + dy * dy
            var far = 0.0, at = i
            for k in (i + 1)..<j {
                let p = line[k].p, t = l2 > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l2, 0), 1) : 0
                let d = hypot(p.x - a.x - dx * t, p.y - a.y - dy * t)
                if d > far { far = d; at = k }
            }
            if far > tolerance {
                keep[at] = true
                open += [(i, at), (at, j)]
            }
        }
        return line.indices.filter { keep[$0] }.map { line[$0] }
    }
}
