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
    var recenterToken: Int
    var userLocation: CLLocationCoordinate2D?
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
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.sync(map)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: MapView
        private var styleReady = false
        private var shownRouteVersion = -1
        private var shownRecenter = 0
        private var pin: MLNPointAnnotation?
        private var centeredOnUser = false

        init(_ parent: MapView) {
            self.parent = parent
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let map = gesture.view as? MLNMapView else { return }
            let point = gesture.location(in: map)
            parent.onPick(map.convert(point, toCoordinateFrom: map))
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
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
            styleReady = true
            shownRouteVersion = -1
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

            // Route line.
            guard styleReady,
                  parent.routeVersion != shownRouteVersion,
                  let source = map.style?.source(withIdentifier: "govia-route") as? MLNShapeSource
            else { return }
            shownRouteVersion = parent.routeVersion

            var coords = parent.route
            guard coords.count >= 2 else {
                source.shape = nil
                return
            }
            source.shape = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
            map.setVisibleCoordinates(&coords,
                                      count: UInt(coords.count),
                                      edgePadding: UIEdgeInsets(top: 140, left: 50, bottom: 300, right: 50),
                                      animated: true)
        }
    }
}
