import CoreLocation
import MapKit
import UIKit

/// Renders compact, heading-up 240x240 JPEG map tiles on the iPhone using MapKit's
/// `MKMapSnapshotter` + CoreGraphics route overlay, then splits the Base64 payload into
/// Wear Engine P2P JSON chunks (`<= 800 B` each) for the Watch's zero-canvas `navimg` page.
enum WatchMapSnapshotter {
    struct Frame {
        let id: Int
        let chunks: [String]
        let byteCount: Int
    }

    private static let pixelSize = CGSize(width: 240, height: 240)
    private static let maxB64ChunkChars = 680

    /// Renders a heading-up JPEG snapshot with the route polyline drawn on top and returns
    /// ready-to-send P2P JSON packets: `{"t":"img","id":<id>,"i":<idx>,"n":<total>,"d":"<b64>"}`.
    static func renderFrame(
        id: Int,
        center: CLLocationCoordinate2D,
        headingDeg: Double,
        zoom: WatchSettings.Zoom,
        style: WatchSettings.HDMapStyle,
        showPOI: Bool,
        showBuildings: Bool,
        routeCoords: [CLLocationCoordinate2D],
        offRouteGuide: (from: CLLocationCoordinate2D, to: CLLocationCoordinate2D)? = nil
    ) async -> Frame? {
        let isLight = style.isLight
        let cameraDist: CLLocationDistance
        switch zoom {
        case .near: cameraDist = 520
        case .medium: cameraDist = 820
        case .far: cameraDist = 1250
        }

        // MapKit's default vertical FOV is ~30 deg -> visible ground height ~= 0.536 * cameraDist.
        // Shifting center forward by 0.065 * cameraDist places the rider coordinate cleanly at ~62%
        // from the top, matching nav_arrow.png on both Fit 4 and GT 5 Pro.
        let lookAheadM = cameraDist * 0.065
        let aheadCenter = offsetCoordinate(center, meters: lookAheadM, bearingDeg: headingDeg)

        let options = MKMapSnapshotter.Options()
        options.size = pixelSize
        options.scale = 1.0
        options.traitCollection = UITraitCollection(userInterfaceStyle: isLight ? .light : .dark)

        let poiFilter: MKPointOfInterestFilter = showPOI ? .includingAll : .excludingAll
        if #available(iOS 17.0, *) {
            switch style {
            case .satellite:
                let cfg = MKHybridMapConfiguration(elevationStyle: .flat)
                cfg.pointOfInterestFilter = poiFilter
                cfg.showsTraffic = false
                options.preferredConfiguration = cfg
            case .darkSimple, .lightSimple:
                let cfg = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
                cfg.pointOfInterestFilter = poiFilter
                cfg.showsTraffic = false
                options.preferredConfiguration = cfg
            case .darkModern, .lightModern:
                let cfg = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
                cfg.pointOfInterestFilter = poiFilter
                cfg.showsTraffic = false
                options.preferredConfiguration = cfg
            }
        } else {
            switch style {
            case .satellite:
                options.mapType = .hybrid
            case .darkSimple, .lightSimple:
                options.mapType = .mutedStandard
            case .darkModern, .lightModern:
                options.mapType = .standard
            }
            options.pointOfInterestFilter = poiFilter
            options.showsBuildings = showBuildings
        }

        let camera = MKMapCamera(
            lookingAtCenter: aheadCenter,
            fromDistance: cameraDist,
            pitch: 0,
            heading: headingDeg
        )
        options.camera = camera

        let snapshotter = MKMapSnapshotter(options: options)
        let snapshot: MKMapSnapshotter.Snapshot
        do {
            snapshot = try await snapshotter.start()
        } catch {
            return nil
        }

        // Draw crisp anti-aliased route polyline onto the 240x240 snapshot.
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: fmt)
        let composed = renderer.image { ctx in
            snapshot.image.draw(at: .zero)
            guard routeCoords.count >= 2 else { return }

            let cg = ctx.cgContext
            cg.setLineCap(.round)
            cg.setLineJoin(.round)

            // Collect nearby route vertices (skip far-away points to keep path light).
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
                let pt = snapshot.point(for: coord)
                if let prev = lastPt, hypot(pt.x - prev.x, pt.y - prev.y) < 1.5 {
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

            // Outer casing for high contrast on both dark and light maps.
            cg.addPath(path)
            cg.setStrokeColor(isLight ? UIColor.white.cgColor : UIColor(red: 0.03, green: 0.25, blue: 0.22, alpha: 1).cgColor)
            cg.setLineWidth(11.0)
            cg.strokePath()

            // Inner GoVia teal route ribbon.
            cg.addPath(path)
            cg.setStrokeColor(UIColor(red: 0.086, green: 0.702, blue: 0.604, alpha: 1).cgColor)
            cg.setLineWidth(7.0)
            cg.strokePath()

            // When slightly off-route (offState == 1), draw a crisp dashed amber guide back to the route.
            if let guide = offRouteGuide {
                let pFrom = snapshot.point(for: guide.from)
                let pTo = snapshot.point(for: guide.to)
                cg.saveGState()
                cg.setLineDash(phase: 0, lengths: [8, 6])
                cg.setStrokeColor(UIColor(red: 1.0, green: 0.70, blue: 0.0, alpha: 1).cgColor)
                cg.setLineWidth(5.0)
                cg.move(to: pFrom)
                cg.addLine(to: pTo)
                cg.strokePath()
                cg.setLineDash(phase: 0, lengths: [])
                cg.setFillColor(UIColor(red: 1.0, green: 0.70, blue: 0.0, alpha: 1).cgColor)
                cg.fillEllipse(in: CGRect(x: pTo.x - 5, y: pTo.y - 5, width: 10, height: 10))
                cg.restoreGState()
            }
        }

        // Compress JPEG cleanly under ~8.5 KB so BLE transfer stays fast (< 0.6s).
        var jpeg = composed.jpegData(compressionQuality: 0.44)
        if let d = jpeg, d.count > 8500 {
            jpeg = composed.jpegData(compressionQuality: 0.32)
        }
        if let d = jpeg, d.count > 10500 {
            jpeg = composed.jpegData(compressionQuality: 0.24)
        }
        guard let data = jpeg, !data.isEmpty, data.count <= 14_000 else { return nil }

        let b64 = data.base64EncodedString()
        let total = (b64.count + maxB64ChunkChars - 1) / maxB64ChunkChars
        guard total > 0 && total <= 28 else { return nil }

        var chunks: [String] = []
        chunks.reserveCapacity(total)
        var start = b64.startIndex
        for idx in 0..<total {
            let end = b64.index(start, offsetBy: maxB64ChunkChars, limitedBy: b64.endIndex) ?? b64.endIndex
            let slice = b64[start..<end]
            chunks.append("{\"t\":\"img\",\"id\":\(id),\"i\":\(idx),\"n\":\(total),\"d\":\"\(slice)\"}")
            start = end
        }
        return Frame(id: id, chunks: chunks, byteCount: data.count)
    }

    private static func offsetCoordinate(_ coord: CLLocationCoordinate2D, meters: Double, bearingDeg: Double) -> CLLocationCoordinate2D {
        let rad = bearingDeg * .pi / 180.0
        let dLat = (meters * cos(rad)) / 111_320.0
        let cosLat = max(0.1, cos(coord.latitude * .pi / 180.0))
        let dLon = (meters * sin(rad)) / (111_320.0 * cosLat)
        return CLLocationCoordinate2D(latitude: coord.latitude + dLat, longitude: coord.longitude + dLon)
    }
}
