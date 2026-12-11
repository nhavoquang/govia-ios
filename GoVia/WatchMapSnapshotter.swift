import CoreLocation
import MapKit
import MapLibre
import UIKit

/// Renders heading-up map frames for the watch's `navimg` page: a MapLibre (OpenFreeMap / OpenStreetMap) snapshot at
/// half the watch resolution plus a margin, with the route drawn on top, quantised to a fixed 64-colour palette,
/// run-length encoded and split into Wear Engine P2P JSON chunks (each well under 900 B).
/// The watch shows the frame at 2x so it fills the screen, and slides it between frames using the live `pos` packets.
enum WatchMapSnapshotter {
    struct Frame {
        let id: Int
        let chunks: [String]
        let byteCount: Int
    }

    /// Image pixels shown per screen pixel (the watch scales by this).
    static let scale = 2
    /// Extra image pixels on every side, so the watch can slide the frame between two frames without gaps.
    static let margin = 14

    static func screenSize(round: Bool) -> (w: Int, h: Int) { round ? (466, 466) : (408, 480) }
    static func imageSize(round: Bool, scale sc: Int = scale, northUp: Bool = false) -> (w: Int, h: Int) {
        let s = screenSize(round: round)
        if northUp {
            // A north-up square the watch rotates: it must still cover the screen at any angle, plus 60 px of slide room.
            // 270 / 345 = distance (screen px) from the arrow (58% down) to the farthest visible point.
            let side = Int((2 * ((round ? 270.0 : 345.0) + 60.0) / Double(sc)).rounded(.up))
            return (side, side)
        }
        return (s.w / sc + 2 * margin, s.h / sc + 2 * margin)
    }

    /// One signed watch build can try several ways of sending the picture: the phone picks the mode (Settings > HD test mode).
    struct TestMode {
        let label: String
        let scale: Int
        /// 0 = 64-colour RLE (`.bin`), 1 = PNG, 2 = JPEG (the watch writes the file and shows it).
        let format: Int
        /// RLE bytes (or file bytes) per message.
        let payloadBytes: Int
        let pacingMs: Int
        /// true = the map is drawn north-up and the watch rotates it to the heading (sent in `nu`).
        var northUp = false
        /// Image messages in flight at once.
        var window = 1
    }
    /// Tile sending options (Settings > 2D HD): the picture is a 3x3 ring of north-up tiles, one at a time.
    static let testModes: [TestMode] = [
        TestMode(label: "0 · Mảnh 128 px, tin 1500 B, gửi lần lượt", scale: 3, format: 0, payloadBytes: 1500, pacingMs: 0),
        TestMode(label: "1 · Mảnh 128 px, tin 1500 B, 4 gói cùng lúc", scale: 3, format: 0, payloadBytes: 1500, pacingMs: 0, window: 4),
        TestMode(label: "2 · Mảnh 128 px, tin 560 B, gửi lần lượt", scale: 3, format: 0, payloadBytes: 560, pacingMs: 0),
        TestMode(label: "3 · Mảnh 128 px, tin 560 B, 4 gói cùng lúc", scale: 3, format: 0, payloadBytes: 560, pacingMs: 0, window: 4),
        TestMode(label: "4 · Mảnh phóng 4x (rộng hơn, mờ hơn), 4 gói cùng lúc", scale: 4, format: 0, payloadBytes: 1500, pacingMs: 0, window: 4),
    ]
    static func testMode(_ i: Int) -> TestMode { testModes[min(max(i, 0), testModes.count - 1)] }

    /// 2 bits per channel; index = r*16 + g*4 + b. True AMOLED black (0) & pure white (255) for crisp dark-map contrast.
    private static let levels: [Int] = [0, 72, 160, 255]
    private static let maxChunks = 250
    /// Why the last `renderFrame` returned nil (sent to the watch status line for diagnosis).
    static var lastFailure = ""
    /// The rider sits 8 % of the screen height below the screen centre.
    private static let lookAheadFrac = 0.08

    /// Visible ground height of the whole screen, in metres.
    static func visibleHeightM(_ zoom: WatchSettings.Zoom) -> Double {
        switch zoom {
        case .near: return 300
        case .medium: return 450
        case .far: return 700
        }
    }

    private struct Base {
        let image: UIImage
        let point: (CLLocationCoordinate2D) -> CGPoint
    }

    /// Renders one frame and returns ready-to-send packets:
    /// `{"t":"img","id":<id>,"i":<idx>,"n":<total>,"o":<start pixel>,"d":"<b64 RLE>"}`; chunk 0 also carries the frame
    /// geometry (`c` rider lat/lon, `h` heading, `q` metres per image pixel x100, `w`/`x` size, `k` scale).
    static func renderFrame(
        id: Int,
        center: CLLocationCoordinate2D,
        headingDeg: Double,
        zoom: WatchSettings.Zoom,
        style: WatchSettings.HDMapStyle,
        showPOI: Bool,
        showBuildings: Bool,
        routeCoords: [CLLocationCoordinate2D],
        offRouteGuide: (from: CLLocationCoordinate2D, to: CLLocationCoordinate2D)? = nil,
        round: Bool = false,
        mode: Int = 0,
        tileSlot: Int? = nil
    ) async -> Frame? {
        let isLight = style.isLight
        let tm = testMode(mode)
        let nu = tm.northUp || tileSlot != nil
        let (w, h) = tileSlot != nil ? (tileSize, tileSize) : imageSize(round: round, scale: tm.scale, northUp: nu)
        let scr = screenSize(round: round)
        let scrImgH = Double(scr.h / tm.scale)
        let mpp = visibleHeightM(zoom) / scrImgH
        let camHeading: Double = nu ? 0 : headingDeg
        let aheadCenter = nu ? center : offsetCoordinate(center, meters: lookAheadFrac * scrImgH * mpp, bearingDeg: headingDeg)
        let size = CGSize(width: w, height: h)

        let base: Base?
        if style == .satellite {
            base = await mapKitBase(center: aheadCenter, heading: camHeading, mpp: mpp, size: size, showPOI: showPOI)
        } else {
            base = await mapLibreBase(center: aheadCenter, heading: camHeading, mpp: mpp, size: size, style: style)
        }
        guard let base else { lastFailure = "snap nil"; return nil }
        guard !Task.isCancelled else { lastFailure = "cancel"; return nil }

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: fmt)
        let composed = renderer.image { ctx in
            base.image.draw(in: CGRect(origin: .zero, size: size))
            guard routeCoords.count >= 2 else { return }

            let cg = ctx.cgContext
            cg.setLineCap(.round)
            cg.setLineJoin(.round)

            let path = CGMutablePath()
            var started = false
            var lastPt: CGPoint?
            for coord in routeCoords {
                let dLat = abs(coord.latitude - center.latitude)
                let dLon = abs(coord.longitude - center.longitude)
                if dLat > 0.025 || dLon > 0.025 {
                    started = false
                    lastPt = nil
                    continue
                }
                let pt = base.point(coord)
                if let prev = lastPt, hypot(pt.x - prev.x, pt.y - prev.y) < 1.0 {
                    continue
                }
                if !started {
                    path.move(to: pt)
                    started = true
                } else {
                    path.addLine(to: pt)
                }
                lastPt = pt
            }
            guard !path.isEmpty else { return }

            cg.addPath(path)
            cg.setStrokeColor(isLight ? UIColor.white.cgColor : UIColor(red: 0.03, green: 0.25, blue: 0.22, alpha: 1).cgColor)
            cg.setLineWidth(7.0)
            cg.strokePath()

            cg.addPath(path)
            cg.setStrokeColor(UIColor(red: 0.086, green: 0.702, blue: 0.604, alpha: 1).cgColor)
            cg.setLineWidth(4.5)
            cg.strokePath()

            if let guide = offRouteGuide {
                let pFrom = base.point(guide.from)
                let pTo = base.point(guide.to)
                cg.saveGState()
                cg.setLineDash(phase: 0, lengths: [5, 4])
                cg.setStrokeColor(UIColor(red: 1.0, green: 0.70, blue: 0.0, alpha: 1).cgColor)
                cg.setLineWidth(3.0)
                cg.move(to: pFrom)
                cg.addLine(to: pTo)
                cg.strokePath()
                cg.setLineDash(phase: 0, lengths: [])
                cg.setFillColor(UIColor(red: 1.0, green: 0.70, blue: 0.0, alpha: 1).cgColor)
                cg.fillEllipse(in: CGRect(x: pTo.x - 3, y: pTo.y - 3, width: 6, height: 6))
                cg.restoreGState()
            }
        }

        guard let cgImage = composed.cgImage else { return nil }
        let rgba = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
        rgba.initialize(repeating: 0, count: w * h * 4)
        defer { rgba.deallocate() }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let bctx = CGContext(data: rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Nearest of the 4 levels per channel (thresholds are the midpoints between levels).
        @inline(__always) func q(_ v: UInt8) -> Int {
            let x = Int(v)
            return x < 44 ? 0 : (x < 116 ? 1 : (x < 196 ? 2 : 3))
        }
        let total = w * h
        var pal = [UInt8](repeating: 0, count: total)
        for i in 0..<total {
            let o = i * 4
            pal[i] = UInt8(q(rgba[o]) * 16 + q(rgba[o + 1]) * 4 + q(rgba[o + 2]))
        }

        let meta = String(format: ",\"c\":[%.5f,%.5f],\"h\":%d,\"q\":%d,\"w\":%d,\"x\":%d,\"k\":%d",
                          center.latitude, center.longitude, Int(camHeading.rounded()) % 360,
                          Int((mpp * 100).rounded()), w, h, tm.scale) + (nu ? ",\"nu\":1" : "")
        // A tile: the watch needs the slot and tile size in every piece (pieces may arrive in any order).
        let common = tileSlot.map { ",\"s\":\($0),\"w\":\(w)" } ?? ""
        if tm.format != 0 && tileSlot == nil {
            // PNG / JPEG: the watch writes the bytes to a file (`o` = byte offset) and its own decoder shows it.
            let data: Data?
            if tm.format == 1 {
                // Redraw the picture with the reduced palette so the PNG is flat colour and small.
                for i in 0..<total {
                    let p = Int(pal[i]), o = i * 4
                    rgba[o] = UInt8(levels[(p >> 4) & 3]); rgba[o + 1] = UInt8(levels[(p >> 2) & 3])
                    rgba[o + 2] = UInt8(levels[p & 3]); rgba[o + 3] = 255
                }
                data = bctx.makeImage().flatMap { UIImage(cgImage: $0).pngData() }
            } else {
                data = composed.jpegData(compressionQuality: 0.5)
            }
            guard let data, !data.isEmpty else { lastFailure = "encode nil"; return nil }
            var fchunks: [String] = []
            var off = 0
            while off < data.count {
                let end = min(off + tm.payloadBytes, data.count)
                let b64 = data.subdata(in: off..<end).base64EncodedString()
                let extra = fchunks.isEmpty ? meta : ""
                fchunks.append("{\"t\":\"img\",\"id\":\(id),\"i\":\(fchunks.count),\"n\":@@N@@,\"o\":\(off),\"f\":\(tm.format)\(extra),\"d\":\"\(b64)\"}")
                off = end
            }
            guard fchunks.count > 0, fchunks.count <= maxChunks else { lastFailure = "chunks \(fchunks.count)"; return nil }
            let fn = fchunks.count
            fchunks = fchunks.map { $0.replacingOccurrences(of: "@@N@@", with: String(fn)) }
            return Frame(id: id, chunks: fchunks, byteCount: data.count)
        }
        let pxCap = tm.payloadBytes >= 1500 ? 2500 : (tm.payloadBytes > 420 ? 2000 : 1200)
        var chunks: [String] = []
        var cur: [UInt8] = []
        var curStart = 0
        var curPx = 0
        func flush() {
            guard !cur.isEmpty else { return }
            let b64 = Data(cur).base64EncodedString()
            let extra = chunks.isEmpty ? meta : ""
            chunks.append("{\"t\":\"img\",\"id\":\(id),\"i\":\(chunks.count),\"n\":@@N@@,\"o\":\(curStart)\(common)\(extra),\"d\":\"\(b64)\"}")
            curStart += curPx
            cur.removeAll(keepingCapacity: true)
            curPx = 0
        }
        var px = 0
        while px < total {
            let idx = pal[px]
            var run = 1
            while px + run < total, run < 255, pal[px + run] == idx { run += 1 }
            var left = run
            while left > 0 {
                let take = min(left, pxCap - curPx)
                cur.append(UInt8(take)); cur.append(idx)
                curPx += take
                left -= take
                if curPx >= pxCap || cur.count >= tm.payloadBytes { flush() }
            }
            px += run
        }
        flush()
        guard chunks.count > 0, chunks.count <= maxChunks else { lastFailure = "chunks \(chunks.count)"; return nil }
        let n = chunks.count
        chunks = chunks.map { $0.replacingOccurrences(of: "@@N@@", with: String(n)) }
        return Frame(id: id, chunks: chunks, byteCount: chunks.reduce(0) { $0 + $1.utf8.count })
    }

    // MARK: - Tile grid (fixed world grid anchored at the first rider position)

    static let tileSize = 160

    struct TileKey: Hashable { let i: Int; let j: Int }

    /// Ground size of one tile in metres.
    static func tileMeters(zoom: WatchSettings.Zoom, round: Bool, scale: Int) -> Double {
        let mpp = visibleHeightM(zoom) / Double(screenSize(round: round).h / scale)
        return Double(tileSize) * mpp
    }

    private static func local(_ c: CLLocationCoordinate2D, _ a: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        ((c.longitude - a.longitude) * cos(a.latitude * .pi / 180) * 111_320, (c.latitude - a.latitude) * 110_540)
    }

    static func tileKey(_ c: CLLocationCoordinate2D, anchor: CLLocationCoordinate2D, tileM: Double) -> TileKey {
        let p = local(c, anchor)
        return TileKey(i: Int((p.x / tileM).rounded(.down)), j: Int((p.y / tileM).rounded(.down)))
    }

    static func tileCenter(_ k: TileKey, anchor: CLLocationCoordinate2D, tileM: Double) -> CLLocationCoordinate2D {
        let x = (Double(k.i) + 0.5) * tileM, y = (Double(k.j) + 0.5) * tileM
        return CLLocationCoordinate2D(latitude: anchor.latitude + y / 110_540,
                                      longitude: anchor.longitude + x / (cos(anchor.latitude * .pi / 180) * 111_320))
    }

    /// The missing tile of the 3x3 ring around the rider that is nearest to a point ahead of the rider.
    static func nextTile(center: CLLocationCoordinate2D, headingDeg: Double, aheadFrac: Double,
                         anchor: CLLocationCoordinate2D, tileM: Double, have: Set<TileKey>,
                         ahead: CLLocationCoordinate2D? = nil) -> TileKey? {
        let me = tileKey(center, anchor: anchor, tileM: tileM)
        let p = local(center, anchor)
        let hr = headingDeg * .pi / 180
        var ax = p.x + sin(hr) * tileM * aheadFrac, ay = p.y + cos(hr) * tileM * aheadFrac
        if let a = ahead { let q = local(a, anchor); ax = q.x; ay = q.y }
        if !have.contains(me) { return me }
        var best: (TileKey, Double)?
        for di in -1...1 {
            for dj in -1...1 {
                let k = TileKey(i: me.i + di, j: me.j + dj)
                if have.contains(k) { continue }
                let cx = (Double(k.i) + 0.5) * tileM, cy = (Double(k.j) + 0.5) * tileM
                let d = hypot(cx - ax, cy - ay)
                if best == nil || d < best!.1 { best = (k, d) }
            }
        }
        return best?.0
    }

    /// Slot to reuse: the one holding the tile farthest from the rider's tile.
    static func farthestSlot(_ slots: [TileKey?], from me: TileKey) -> Int {
        var best = 0, bestD = -1
        for (n, s) in slots.enumerated() {
            let d = s.map { max(abs($0.i - me.i), abs($0.j - me.j)) } ?? 99
            if d > bestD { bestD = d; best = n }
        }
        return best
    }

    // MARK: - Map sources

    /// OpenFreeMap vector tiles (OpenStreetMap data) through MapLibre: the same source as the phone's own map.
    @MainActor
    private static func mapLibreBase(center: CLLocationCoordinate2D, heading: Double, mpp: Double,
                                     size: CGSize, style: WatchSettings.HDMapStyle) async -> Base? {
        guard let styleURL = await styleURL(for: style) else { lastFailure = "style nil"; return nil }
        let zoom = log2(78_271.517 * cos(center.latitude * .pi / 180) / mpp)
        let cam = MLNMapCamera(lookingAtCenter: center, altitude: 1000, pitch: 0, heading: heading)
        let opts = MLNMapSnapshotOptions(styleURL: styleURL, camera: cam, size: size)
        opts.zoomLevel = zoom
        opts.scale = 1
        let snapper = MLNMapSnapshotter(options: opts)
        final class Once { var done = false }
        let once = Once()
        return await withCheckedContinuation { (cont: CheckedContinuation<Base?, Never>) in
            snapper.start { snapshot, _ in
                _ = snapper // keep the snapshotter alive until it finishes
                guard !once.done else { return }
                once.done = true
                if let snapshot {
                    cont.resume(returning: Base(image: snapshot.image, point: { snapshot.point(for: $0) }))
                } else {
                    cont.resume(returning: nil)
                }
            }
            // A snapshot that never calls back would block every later frame: give up after 12 s.
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                guard !once.done else { return }
                once.done = true
                Self.lastFailure = "timeout"
                cont.resume(returning: nil)
            }
        }
    }

    private static var darkStyleURL: URL?

    /// Light styles come straight from OpenFreeMap. The dark style is OpenFreeMap's `positron` with its colours
    /// replaced (dark land, lighter grey roads, light text), saved once in the caches folder.
    private static func styleURL(for style: WatchSettings.HDMapStyle) async -> URL? {
        let name = style == .lightModern ? "bright" : "positron"
        guard let remote = URL(string: "https://tiles.openfreemap.org/styles/\(name)") else { return nil }
        if style.isLight { return remote }
        if let u = darkStyleURL, FileManager.default.fileExists(atPath: u.path) { return u }
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let file = dir.appendingPathComponent("watch-dark-style.json")
        if FileManager.default.fileExists(atPath: file.path) {
            darkStyleURL = file
            return file
        }
        guard let (data, _) = try? await URLSession.shared.data(from: remote),
              var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var layers = json["layers"] as? [[String: Any]] else { return nil }
        for i in layers.indices {
            var layer = layers[i]
            let type = layer["type"] as? String ?? ""
            let id = (layer["id"] as? String ?? "").lowercased()
            var paint = layer["paint"] as? [String: Any] ?? [:]
            switch type {
            case "background":
                paint["background-color"] = "#0b0e13"
            case "fill":
                paint["fill-color"] = id.contains("water") ? "#06080b" : (id.contains("building") ? "#171c25" : "#10141b")
                paint.removeValue(forKey: "fill-outline-color")
            case "fill-extrusion":
                paint["fill-extrusion-color"] = "#171c25"
            case "line":
                if id.contains("water") {
                    paint["line-color"] = "#06080b"
                } else if id.contains("casing") || id.contains("outline") {
                    paint["line-color"] = "#0b0e13"
                } else if id.contains("boundary") {
                    paint["line-color"] = "#2a303a"
                } else {
                    paint["line-color"] = "#4b5361"
                }
            case "symbol":
                paint["text-color"] = "#d9dee8"
                paint["text-halo-color"] = "#0b0e13"
            default:
                break
            }
            layer["paint"] = paint
            layers[i] = layer
        }
        json["layers"] = layers
        guard let out = try? JSONSerialization.data(withJSONObject: json), (try? out.write(to: file)) != nil else { return nil }
        darkStyleURL = file
        return file
    }

    /// Satellite only: MapKit has the only imagery source in the app.
    private static func mapKitBase(center: CLLocationCoordinate2D, heading: Double, mpp: Double,
                                   size: CGSize, showPOI: Bool) async -> Base? {
        let options = MKMapSnapshotter.Options()
        options.size = size
        options.scale = 1.0
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        if #available(iOS 17.0, *) {
            let cfg = MKHybridMapConfiguration(elevationStyle: .flat)
            cfg.pointOfInterestFilter = showPOI ? .includingAll : .excludingAll
            options.preferredConfiguration = cfg
        } else {
            options.mapType = .hybrid
        }
        // MapKit's default vertical FOV is ~30 deg -> visible ground height ~= 0.536 * camera distance.
        let dist = mpp * Double(size.height) / 0.536
        options.camera = MKMapCamera(lookingAtCenter: center, fromDistance: dist, pitch: 0, heading: heading)
        guard let snapshot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        return Base(image: snapshot.image, point: { snapshot.point(for: $0) })
    }

    private static func offsetCoordinate(_ coord: CLLocationCoordinate2D, meters: Double, bearingDeg: Double) -> CLLocationCoordinate2D {
        let rad = bearingDeg * .pi / 180.0
        let dLat = (meters * cos(rad)) / 111_320.0
        let cosLat = max(0.1, cos(coord.latitude * .pi / 180.0))
        let dLon = (meters * sin(rad)) / (111_320.0 * cosLat)
        return CLLocationCoordinate2D(latitude: coord.latitude + dLat, longitude: coord.longitude + dLon)
    }
}
