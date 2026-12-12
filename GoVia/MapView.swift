import CoreLocation
import MapLibre
import QuartzCore
import SwiftUI

/// Full-screen OpenStreetMap map (MapLibre + OpenFreeMap vector tiles, both free and open source).
struct MapView: UIViewRepresentable {
    static let styleURL = URL(string: "https://tiles.openfreemap.org/styles/liberty")!
    static let hanoi = CLLocationCoordinate2D(latitude: 21.0285, longitude: 105.8542)

    var destination: CLLocationCoordinate2D?
    var route: [CLLocationCoordinate2D]
    var routeVersion: Int
    /// Other routes to choose from, drawn in grey; tapping one calls `onSelectRoute` with its index.
    var alternatives: [[CLLocationCoordinate2D]] = []
    var selectedRoute = 0
    var alternativesVersion = 0
    var onSelectRoute: (Int) -> Void = { _ in }
    var recenterToken: Int
    var userLocation: CLLocationCoordinate2D?
    var liveLocation: CLLocation? = nil
    var effectiveHeading: Double? = nil
    var isFollowingUser: Bool = false
    var isNavigating: Bool = false
    var signals: [MapSignal] = []
    var speedSigns: [MapSpeedSign] = []
    var alertsVersion: Int = 0
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var onUserGesture: () -> Void = {}
    var onPick: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: Self.styleURL)
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.compassViewPosition = .topRight
        map.compassViewMargins = CGPoint(x: 12, y: 120)
        // Credits are shown in small text in the bottom panel; keep only the small (i) button on the map.
        map.logoView.isHidden = true
        map.attributionButtonPosition = .bottomLeft
        map.attributionButtonMargins = CGPoint(x: 4, y: 4)
        map.setCenter(userLocation ?? Self.hanoi, zoomLevel: 14, animated: false)

        let press = UILongPressGestureRecognizer(target: context.coordinator,
                                                 action: #selector(Coordinator.handleLongPress(_:)))
        press.minimumPressDuration = 0.4
        map.addGestureRecognizer(press)

        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap(_:)))
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.sync(map)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: MapView
        private var styleReady = false
        private var shownRouteVersion = -1
        private var shownAlternatives = -1
        private var shownSelected = -1
        /// A new set of routes arrived; fit the camera once its chosen route is drawn.
        private var needsFit = false
        private var shownRecenter = 0
        private var pin: MLNPointAnnotation?
        private var centeredOnUser = false
        private var lastArrowHeading: Double = 0
        private var lastTrimCoord: CLLocationCoordinate2D?
        private var lastCameraAt: Date = .distantPast
        private var lastCameraHeading: Double = -999
        private var lastCameraCoord: CLLocationCoordinate2D?
        private var shownAlertsVersion = -1
        private var lastContentInset: UIEdgeInsets = .zero
        private var wasNavigating = false
        private var registeredSpeedIcons: Set<Int> = []

        private static func angleDiff(_ a: Double, _ b: Double) -> Double {
            var d = abs(a - b).truncatingRemainder(dividingBy: 360)
            if d > 180 { d = 360 - d }
            return d
        }

        /// Trims the travelled portion of `route` behind `pos`, returning `[snappedPoint] + remainingVertices`.
        /// Falls back to full `route` if `pos` is > 120 m off-route.
        private static func remainingRoute(_ route: [CLLocationCoordinate2D], from pos: CLLocationCoordinate2D) -> [CLLocationCoordinate2D] {
            guard route.count >= 2 else { return route }
            let latScale = 110_540.0
            let lonScale = max(10_000.0, cos(pos.latitude * .pi / 180) * 111_320.0)
            var bestSeg = 0
            var bestT = 0.0
            var bestDist2 = Double.greatestFiniteMagnitude
            for i in 0..<(route.count - 1) {
                let ax = (route[i].longitude - pos.longitude) * lonScale
                let ay = (route[i].latitude - pos.latitude) * latScale
                let bx = (route[i + 1].longitude - pos.longitude) * lonScale
                let by = (route[i + 1].latitude - pos.latitude) * latScale
                let dx = bx - ax, dy = by - ay
                let len2 = dx * dx + dy * dy
                let t = len2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len2)) : 0
                let px = ax + dx * t, py = ay + dy * t
                let d2 = px * px + py * py
                if d2 < bestDist2 {
                    bestDist2 = d2
                    bestSeg = i
                    bestT = t
                }
            }
            guard bestDist2 <= 120.0 * 120.0 else { return route }
            let a = route[bestSeg], b = route[bestSeg + 1]
            let snapped = CLLocationCoordinate2D(
                latitude: a.latitude + (b.latitude - a.latitude) * bestT,
                longitude: a.longitude + (b.longitude - a.longitude) * bestT
            )
            var out: [CLLocationCoordinate2D] = [snapped]
            out.append(contentsOf: route[(bestSeg + 1)...])
            return out.count >= 2 ? out : route
        }

        private static func makeArrowImage() -> UIImage {
            let size = CGSize(width: 40, height: 40)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 20, y: 4))
                path.addLine(to: CGPoint(x: 33, y: 34))
                path.addLine(to: CGPoint(x: 20, y: 27))
                path.addLine(to: CGPoint(x: 7, y: 34))
                path.close()

                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
                UIColor.white.setStroke()
                path.lineWidth = 4.5
                path.lineJoinStyle = .round
                path.stroke()
                cg.restoreGState()

                UIColor(red: 0.08, green: 0.70, blue: 0.60, alpha: 1.0).setFill()
                path.fill()
            }
        }

        /// Draws the angled callout leader line from bottom-left road anchor `(5, 47)` to `(40, 22)`.
        private static func drawLeaderLine(in cg: CGContext) {
            let line = UIBezierPath()
            line.move(to: CGPoint(x: 5, y: 47))
            line.addLine(to: CGPoint(x: 24, y: 24))
            line.addLine(to: CGPoint(x: 40, y: 24))

            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.42).cgColor)
            UIColor(red: 1.0, green: 0.45, blue: 0.62, alpha: 0.95).setStroke()
            line.lineWidth = 4.2
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            line.stroke()
            cg.restoreGState()

            UIColor.white.setStroke()
            line.lineWidth = 2.0
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            line.stroke()

            // Anchor dot on the road centerline
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 1, y: 43, width: 8, height: 8)).fill()
            UIColor(red: 1.0, green: 0.42, blue: 0.20, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 2.5, y: 44.5, width: 5, height: 5)).fill()
        }

        private static func makeTrafficLightImage() -> UIImage {
            let size = CGSize(width: 78, height: 52)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                drawLeaderLine(in: cg)

                let tri = UIBezierPath()
                tri.move(to: CGPoint(x: 57, y: 4))
                tri.addLine(to: CGPoint(x: 74, y: 34))
                tri.addLine(to: CGPoint(x: 40, y: 34))
                tri.close()
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
                UIColor(red: 1.0, green: 0.86, blue: 0.18, alpha: 1).setFill()
                tri.fill()
                cg.restoreGState()
                UIColor(red: 0.88, green: 0.16, blue: 0.14, alpha: 1).setStroke()
                tri.lineWidth = 3.0
                tri.lineJoinStyle = .round
                tri.stroke()

                // 3-lamp traffic light inside warning triangle
                let box = UIBezierPath(roundedRect: CGRect(x: 53.5, y: 14, width: 7, height: 16), cornerRadius: 2.5)
                UIColor(white: 0.12, alpha: 1).setFill()
                box.fill()
                let lamps: [UIColor] = [.systemRed, .systemYellow, .systemGreen]
                for (i, c) in lamps.enumerated() {
                    c.setFill()
                    UIBezierPath(ovalIn: CGRect(x: 55.2, y: 15.5 + CGFloat(i) * 4.6, width: 3.6, height: 3.6)).fill()
                }
            }
        }

        private static func makeCameraWarningImage() -> UIImage {
            let size = CGSize(width: 78, height: 52)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                drawLeaderLine(in: cg)

                let tri = UIBezierPath()
                tri.move(to: CGPoint(x: 57, y: 4))
                tri.addLine(to: CGPoint(x: 74, y: 34))
                tri.addLine(to: CGPoint(x: 40, y: 34))
                tri.close()
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
                UIColor(red: 1.0, green: 0.86, blue: 0.18, alpha: 1).setFill()
                tri.fill()
                cg.restoreGState()
                UIColor(red: 0.88, green: 0.16, blue: 0.14, alpha: 1).setStroke()
                tri.lineWidth = 3.0
                tri.lineJoinStyle = .round
                tri.stroke()

                UIColor(white: 0.1, alpha: 1).setFill()
                UIBezierPath(roundedRect: CGRect(x: 51, y: 20, width: 12, height: 8), cornerRadius: 2).fill()
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 55, y: 22, width: 4, height: 4)).fill()
            }
        }

        private static func makeSpeedSignCalloutImage(limit: Int) -> UIImage {
            let size = CGSize(width: 78, height: 52)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                drawLeaderLine(in: cg)

                let circleRect = CGRect(x: 41, y: 8, width: 32, height: 32)
                let circle = UIBezierPath(ovalIn: circleRect)
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
                UIColor.white.setFill()
                circle.fill()
                cg.restoreGState()
                UIColor(red: 0.88, green: 0.14, blue: 0.14, alpha: 1).setStroke()
                circle.lineWidth = 3.5
                circle.stroke()

                let text = "\(limit)" as NSString
                let font = UIFont.systemFont(ofSize: limit >= 100 ? 11 : 13, weight: .heavy)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
                let tSize = text.size(withAttributes: attrs)
                text.draw(at: CGPoint(x: circleRect.midX - tSize.width / 2, y: circleRect.midY - tSize.height / 2), withAttributes: attrs)
            }
        }

        init(_ parent: MapView) {
            self.parent = parent
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let map = gesture.view as? MLNMapView else { return }
            let point = gesture.location(in: map)
            parent.onPick(map.convert(point, toCoordinateFrom: map))
        }

        /// A tap near a grey route picks it.
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let map = gesture.view as? MLNMapView else { return }
            let p = gesture.location(in: map)
            let box = CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)
            let hits = map.visibleFeatures(in: box, styleLayerIdentifiers: ["govia-alt-line"])
            if let index = (hits.first?.attribute(forKey: "i") as? NSNumber)?.intValue {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                parent.onSelectRoute(index)
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            VietnamSeaLabels.apply(to: style)

            // Routes not chosen: grey, under the chosen one.
            let altSource = MLNShapeSource(identifier: "govia-alts", shape: nil, options: nil)
            style.addSource(altSource)
            let altCasing = MLNLineStyleLayer(identifier: "govia-alt-casing", source: altSource)
            altCasing.lineColor = NSExpression(forConstantValue: UIColor(white: 0.45, alpha: 1))
            altCasing.lineWidth = NSExpression(forConstantValue: 9)
            altCasing.lineCap = NSExpression(forConstantValue: "round")
            altCasing.lineJoin = NSExpression(forConstantValue: "round")
            let altLine = MLNLineStyleLayer(identifier: "govia-alt-line", source: altSource)
            altLine.lineColor = NSExpression(forConstantValue: UIColor(white: 0.75, alpha: 1))
            altLine.lineWidth = NSExpression(forConstantValue: 5)
            altLine.lineCap = NSExpression(forConstantValue: "round")
            altLine.lineJoin = NSExpression(forConstantValue: "round")
            style.addLayer(altCasing)
            style.addLayer(altLine)

            let source = MLNShapeSource(identifier: "govia-route", shape: nil, options: nil)
            style.addSource(source)

            let casing = MLNLineStyleLayer(identifier: "govia-route-casing", source: source)
            casing.lineColor = NSExpression(forConstantValue: UIColor(red: 0.05, green: 0.28, blue: 0.63, alpha: 1))
            casing.lineWidth = NSExpression(forConstantValue: 10)
            casing.lineCap = NSExpression(forConstantValue: "round")
            casing.lineJoin = NSExpression(forConstantValue: "round")

            let line = MLNLineStyleLayer(identifier: "govia-route-line", source: source)
            line.lineColor = NSExpression(forConstantValue: UIColor(red: 0.16, green: 0.6, blue: 1.0, alpha: 1))
            line.lineWidth = NSExpression(forConstantValue: 6)
            line.lineCap = NSExpression(forConstantValue: "round")
            line.lineJoin = NSExpression(forConstantValue: "round")

            style.addLayer(casing)
            style.addLayer(line)

            // Traffic lights & speed cameras along the active route.
            style.setImage(Self.makeTrafficLightImage(), forName: "govia-signal-light")
            style.setImage(Self.makeCameraWarningImage(), forName: "govia-signal-cam")
            let sigSource = MLNShapeSource(identifier: "govia-signals", shape: nil, options: nil)
            style.addSource(sigSource)
            let sigLayer = MLNSymbolStyleLayer(identifier: "govia-signals-layer", source: sigSource)
            sigLayer.iconImageName = NSExpression(forKeyPath: "icon")
            sigLayer.iconAnchor = NSExpression(forConstantValue: "bottom-left")
            sigLayer.iconScale = NSExpression(forConstantValue: 0.92)
            sigLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            sigLayer.iconIgnoresPlacement = NSExpression(forConstantValue: false)
            sigLayer.minimumZoomLevel = 12.5
            style.addLayer(sigLayer)

            // Navigation arrow puck (rotates along route/GPS heading and follows live/simulated movement).
            style.setImage(Self.makeArrowImage(), forName: "govia-arrow")
            let puckSource = MLNShapeSource(identifier: "govia-puck", shape: nil, options: nil)
            style.addSource(puckSource)
            let puckLayer = MLNSymbolStyleLayer(identifier: "govia-puck-layer", source: puckSource)
            puckLayer.iconImageName = NSExpression(forConstantValue: "govia-arrow")
            puckLayer.iconRotationAlignment = NSExpression(forConstantValue: "map")
            puckLayer.iconRotation = NSExpression(forKeyPath: "h")
            puckLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            puckLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            style.addLayer(puckLayer)

            styleReady = true
            shownRouteVersion = -1
            shownAlternatives = -1
            sync(mapView)
        }

        func mapView(_ mapView: MLNMapView, didUpdate userLocation: MLNUserLocation?) {
            guard !centeredOnUser, parent.destination == nil, let c = userLocation?.coordinate,
                  CLLocationCoordinate2DIsValid(c) else { return }
            centeredOnUser = true
            mapView.setCenter(c, zoomLevel: 15, animated: true)
        }

        func mapView(_ mapView: MLNMapView, annotationCanShowCallout annotation: MLNAnnotation) -> Bool {
            false
        }

        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            let userMask: MLNCameraChangeReason = [.gesturePan, .gesturePinch, .gestureRotate,
                                                   .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom, .gestureTilt]
            if !reason.intersection(userMask).isEmpty && parent.isFollowingUser {
                DispatchQueue.main.async { self.parent.onUserGesture() }
            }
        }

        func sync(_ map: MLNMapView) {
            // Shift map focal center upward when bottom card / top turn banner are visible so the
            // navigation arrow puck stays cleanly visible above the bottom sheet.
            let targetInset = UIEdgeInsets(top: parent.topInset, left: 0, bottom: parent.bottomInset, right: 0)
            if targetInset != lastContentInset {
                lastContentInset = targetInset
                map.setContentInset(targetInset, animated: true)
            }

            // Destination pin.
            if let d = parent.destination {
                if let pin {
                    pin.coordinate = d
                } else {
                    let p = MLNPointAnnotation()
                    p.coordinate = d
                    p.title = L("Điểm đến", "Destination")
                    map.addAnnotation(p)
                    pin = p
                }
            } else if let p = pin {
                map.removeAnnotation(p)
                pin = nil
            }

            let startedNav = parent.isNavigating && !wasNavigating
            if !parent.isNavigating && wasNavigating && map.camera.pitch > 1 {
                if let cam = map.camera.copy() as? MLNMapCamera {
                    cam.pitch = 0
                    map.setCamera(cam, withDuration: 0.35, animationTimingFunction: CAMediaTimingFunction(name: .easeOut))
                }
            }
            wasNavigating = parent.isNavigating

            let forceRecenter = parent.recenterToken != shownRecenter || startedNav
            if forceRecenter {
                shownRecenter = parent.recenterToken
                if let c = parent.liveLocation?.coordinate ?? parent.userLocation {
                    let h = parent.effectiveHeading ?? map.camera.heading
                    let pitch: CGFloat = parent.isNavigating ? 52 : 0
                    let alt: CLLocationDistance = parent.isNavigating ? 380 : max(350, map.camera.altitude)
                    let cam = MLNMapCamera(lookingAtCenter: c, altitude: alt, pitch: pitch, heading: h)
                    map.setCamera(cam, withDuration: 0.45,
                                  animationTimingFunction: CAMediaTimingFunction(name: .easeOut))
                    lastCameraAt = Date()
                    lastCameraHeading = h
                    lastCameraCoord = c
                }
            } else if parent.isFollowingUser, !needsFit,
                      let loc = parent.liveLocation, CLLocationCoordinate2DIsValid(loc.coordinate) {
                let now = Date()
                let h = parent.effectiveHeading ?? map.camera.heading
                let moved: Double = lastCameraCoord.map {
                    CLLocation(latitude: $0.latitude, longitude: $0.longitude)
                        .distance(from: CLLocation(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude))
                } ?? 999
                let hDiff = lastCameraHeading < 0 ? 999 : Self.angleDiff(h, lastCameraHeading)
                let needTilt = parent.isNavigating && abs(map.camera.pitch - 52) > 4
                if (now.timeIntervalSince(lastCameraAt) >= 0.22 && (moved >= 2.0 || hDiff >= 3.0)) || needTilt {
                    if let cam = map.camera.copy() as? MLNMapCamera {
                        cam.centerCoordinate = loc.coordinate
                        cam.heading = h
                        if parent.isNavigating {
                            cam.pitch = 52
                            if cam.altitude > 650 { cam.altitude = 420 }
                        }
                        map.setCamera(cam, withDuration: 0.28,
                                      animationTimingFunction: CAMediaTimingFunction(name: .easeOut))
                    }
                    lastCameraAt = now
                    lastCameraHeading = h
                    lastCameraCoord = loc.coordinate
                }
            }

            guard styleReady else { return }

            // Navigation arrow puck synced to real GPS, compass, or RouteSimulator.
            if let puckSource = map.style?.source(withIdentifier: "govia-puck") as? MLNShapeSource {
                if let loc = parent.liveLocation, CLLocationCoordinate2DIsValid(loc.coordinate) {
                    if map.showsUserLocation { map.showsUserLocation = false }
                    if let eh = parent.effectiveHeading {
                        lastArrowHeading = eh
                    } else if loc.course >= 0 {
                        lastArrowHeading = loc.course
                    }
                    let feature = MLNPointFeature()
                    feature.coordinate = loc.coordinate
                    feature.attributes = ["h": lastArrowHeading]
                    puckSource.shape = feature
                } else {
                    if !map.showsUserLocation { map.showsUserLocation = true }
                    puckSource.shape = nil
                }
            }

            // Grey routes to choose from.
            let newSet = parent.alternativesVersion != shownAlternatives
            if newSet || parent.selectedRoute != shownSelected,
               let altSource = map.style?.source(withIdentifier: "govia-alts") as? MLNShapeSource {
                if newSet { needsFit = true }
                shownAlternatives = parent.alternativesVersion
                shownSelected = parent.selectedRoute
                var shapes: [MLNShape & MLNFeature] = []
                if parent.alternatives.count > 1 {
                    for (i, line) in parent.alternatives.enumerated() where i != parent.selectedRoute && line.count >= 2 {
                        var c = line
                        let feature = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                        feature.attributes = ["i": i]
                        shapes.append(feature)
                    }
                }
                altSource.shape = shapes.isEmpty ? nil : MLNShapeCollectionFeature(shapes: shapes)
            }

            // Chosen route line: trim travelled portion behind the arrow as live GPS or Simulator advances.
            let routeChanged = parent.routeVersion != shownRouteVersion
            var trimNeeded = routeChanged
            if !trimNeeded, let loc = parent.liveLocation, parent.route.count >= 2 {
                if let prev = lastTrimCoord {
                    let moved = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                        .distance(from: CLLocation(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude))
                    if moved >= 3.0 { trimNeeded = true }
                } else {
                    trimNeeded = true
                }
            }
            if trimNeeded,
               let source = map.style?.source(withIdentifier: "govia-route") as? MLNShapeSource {
                shownRouteVersion = parent.routeVersion
                if parent.route.count >= 2 {
                    var coords: [CLLocationCoordinate2D]
                    if let loc = parent.liveLocation, CLLocationCoordinate2DIsValid(loc.coordinate) {
                        coords = Self.remainingRoute(parent.route, from: loc.coordinate)
                        lastTrimCoord = loc.coordinate
                    } else {
                        coords = parent.route
                        lastTrimCoord = nil
                    }
                    coords = Self.smoothRouteCorners(coords)
                    source.shape = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
                } else {
                    lastTrimCoord = nil
                    source.shape = nil
                }
            }

            // Traffic lights, speed cameras & speed-limit callout signs along the route.
            if parent.alertsVersion != shownAlertsVersion,
               let style = map.style,
               let sigSource = style.source(withIdentifier: "govia-signals") as? MLNShapeSource {
                shownAlertsVersion = parent.alertsVersion
                var feats: [MLNPointFeature] = parent.signals.map { sig in
                    let f = MLNPointFeature()
                    f.coordinate = sig.location
                    f.attributes = ["icon": sig.kind == .speedCamera ? "govia-signal-cam" : "govia-signal-light"]
                    return f
                }
                for sp in parent.speedSigns {
                    let name = "govia-spd-\(sp.limit)"
                    if !registeredSpeedIcons.contains(sp.limit) {
                        style.setImage(Self.makeSpeedSignCalloutImage(limit: sp.limit), forName: name)
                        registeredSpeedIcons.insert(sp.limit)
                    }
                    let f = MLNPointFeature()
                    f.coordinate = sp.location
                    f.attributes = ["icon": name]
                    feats.append(f)
                }
                sigSource.shape = feats.isEmpty ? nil : MLNShapeCollectionFeature(shapes: feats)
            }

            // Fit the camera when a new set of routes arrives (all of them, so every choice is
            // visible), not when another one of them is picked.
            guard needsFit else { return }
            var all = parent.alternatives.isEmpty ? parent.route : parent.alternatives.flatMap { $0 }
            guard all.count >= 2 else { return }
            needsFit = false
            // The padding comes on top of the map's content inset (the search bar and the card are in it already):
            // until December 2026 it repeated them (140 + 300 more), and the route showed as a small squiggle. The card
            // with the route choices is about 160 pt taller than its inset.
            map.setVisibleCoordinates(&all,
                                      count: UInt(all.count),
                                      edgePadding: UIEdgeInsets(top: 40, left: 36, bottom: 170, right: 36),
                                      animated: true)
        }

        /// Rounds sharp polygonal corners (roundabouts, intersections) with clamped quadratic Bezier
        /// fillets (<= 10 m from each corner) so curves look modern & smooth without drifting off straight roads.
        private static func smoothRouteCorners(_ coords: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
            guard coords.count >= 3 else { return coords }
            var out: [CLLocationCoordinate2D] = []
            out.reserveCapacity(coords.count * 2)
            out.append(coords[0])
            let mLat = 111_320.0
            for i in 1..<(coords.count - 1) {
                let p0 = coords[i - 1], p1 = coords[i], p2 = coords[i + 1]
                let cosL = cos(p1.latitude * .pi / 180.0)
                let v1x = (p1.longitude - p0.longitude) * mLat * cosL
                let v1y = (p1.latitude - p0.latitude) * mLat
                let v2x = (p2.longitude - p1.longitude) * mLat * cosL
                let v2y = (p2.latitude - p1.latitude) * mLat
                let l1 = hypot(v1x, v1y), l2 = hypot(v2x, v2y)
                if l1 > 2.0, l2 > 2.0 {
                    let cosA = max(-1.0, min(1.0, (v1x * v2x + v1y * v2y) / (l1 * l2)))
                    // Round bends between ~14 deg and ~155 deg
                    if cosA < 0.97 && cosA > -0.91 {
                        let cut1 = min(l1 * 0.38, 10.0) / l1
                        let cut2 = min(l2 * 0.38, 10.0) / l2
                        let aLat = p1.latitude - (p1.latitude - p0.latitude) * cut1
                        let aLon = p1.longitude - (p1.longitude - p0.longitude) * cut1
                        let bLat = p1.latitude + (p2.latitude - p1.latitude) * cut2
                        let bLon = p1.longitude + (p2.longitude - p1.longitude) * cut2
                        for t in [0.0, 0.33, 0.67, 1.0] {
                            let u = 1.0 - t
                            let lat = u * u * aLat + 2 * u * t * p1.latitude + t * t * bLat
                            let lon = u * u * aLon + 2 * u * t * p1.longitude + t * t * bLon
                            out.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                        }
                        continue
                    }
                }
                out.append(p1)
            }
            out.append(coords[coords.count - 1])
            return out
        }
    }
}
