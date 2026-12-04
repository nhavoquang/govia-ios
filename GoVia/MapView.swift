import CoreLocation
import MapLibre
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

        func sync(_ map: MLNMapView) {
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

            if parent.recenterToken != shownRecenter {
                shownRecenter = parent.recenterToken
                if let c = parent.userLocation {
                    map.setCenter(c, zoomLevel: max(map.zoomLevel, 15), animated: true)
                }
            }

            guard styleReady else { return }

            // Navigation arrow puck synced to real GPS or RouteSimulator.
            if let puckSource = map.style?.source(withIdentifier: "govia-puck") as? MLNShapeSource {
                if let loc = parent.liveLocation, CLLocationCoordinate2DIsValid(loc.coordinate) {
                    if map.showsUserLocation { map.showsUserLocation = false }
                    if loc.course >= 0 { lastArrowHeading = loc.course }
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

            // Chosen route line.
            if parent.routeVersion != shownRouteVersion,
               let source = map.style?.source(withIdentifier: "govia-route") as? MLNShapeSource {
                shownRouteVersion = parent.routeVersion
                var coords = parent.route
                source.shape = coords.count >= 2
                    ? MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count)) : nil
            }

            // Fit the camera when a new set of routes arrives (all of them, so every choice is
            // visible), not when another one of them is picked.
            guard needsFit else { return }
            var all = parent.alternatives.isEmpty ? parent.route : parent.alternatives.flatMap { $0 }
            guard all.count >= 2 else { return }
            needsFit = false
            map.setVisibleCoordinates(&all,
                                      count: UInt(all.count),
                                      edgePadding: UIEdgeInsets(top: 140, left: 50, bottom: 300, right: 50),
                                      animated: true)
        }
    }
}
