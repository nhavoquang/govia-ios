import CoreLocation
import MapLibre
import UIKit

/// Map labels for Vietnam's sea areas: hides the foreign names of the
/// Paracel / Spratly islands and the sea from the base map and draws the
/// Vietnamese names instead.
enum VietnamSeaLabels {
    /// Names hidden on the base map's "place" and "water_name" labels.
    static let hiddenNames: [String] = [
        "Paracel Islands", "Spratly Islands", "South China Sea",
        "Xisha Islands", "Nansha Islands", "Xisha Qundao", "Nansha Qundao",
        "Xīshā Qúndǎo", "Nánshā Qúndǎo", "Nan Hai", "Nánhǎi", "Nanhai",
        "西沙群岛", "南沙群岛", "南海", "中国南海", "西沙群島", "南沙群島",
        "Quần đảo Hoàng Sa", "Quần đảo Trường Sa", "Biển Đông",
    ]

    struct Label {
        let text: String
        let coordinate: CLLocationCoordinate2D
    }

    static let labels: [Label] = [
        Label(text: "Quần đảo Hoàng Sa (Việt Nam)",
              coordinate: CLLocationCoordinate2D(latitude: 16.5, longitude: 112.0)),
        Label(text: "Quần đảo Trường Sa (Việt Nam)",
              coordinate: CLLocationCoordinate2D(latitude: 9.8, longitude: 114.3)),
        Label(text: "Biển Đông",
              coordinate: CLLocationCoordinate2D(latitude: 13.5, longitude: 114.5)),
    ]

    static let sourceLayers: Set<String> = ["place", "water_name"]

    /// Keeps a base-map feature only when none of its name fields is hidden.
    static var keepPredicate: NSPredicate {
        NSPredicate(format: "NOT (name IN %@) AND NOT (%K IN %@) AND NOT (%K IN %@) AND NOT (%K IN %@)",
                    hiddenNames, "name:en", hiddenNames, "name_en", hiddenNames, "name:latin", hiddenNames)
    }

    static func apply(to style: MLNStyle) {
        for layer in style.layers {
            guard let symbols = layer as? MLNSymbolStyleLayer,
                  let sourceLayer = symbols.sourceLayerIdentifier,
                  sourceLayers.contains(sourceLayer) else { continue }
            if let existing = symbols.predicate {
                symbols.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [existing, keepPredicate])
            } else {
                symbols.predicate = keepPredicate
            }
        }

        let features: [MLNPointFeature] = labels.map {
            let f = MLNPointFeature()
            f.coordinate = $0.coordinate
            f.attributes = ["t": $0.text]
            return f
        }
        let source = MLNShapeSource(identifier: "govia-vn-sea",
                                    shape: MLNShapeCollectionFeature(shapes: features), options: nil)
        style.addSource(source)
        let layer = MLNSymbolStyleLayer(identifier: "govia-vn-sea-labels", source: source)
        layer.text = NSExpression(forKeyPath: "t")
        layer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Italic"])
        layer.textFontSize = NSExpression(forConstantValue: 13)
        layer.textColor = NSExpression(forConstantValue: UIColor(red: 0.29, green: 0.37, blue: 0.57, alpha: 1))
        layer.textHaloColor = NSExpression(forConstantValue: UIColor(white: 1, alpha: 0.7))
        layer.textHaloWidth = NSExpression(forConstantValue: 1.2)
        layer.textLetterSpacing = NSExpression(forConstantValue: 0.1)
        layer.maximumTextWidth = NSExpression(forConstantValue: 9)
        layer.textAllowsOverlap = NSExpression(forConstantValue: true)
        layer.minimumZoomLevel = 3
        style.addLayer(layer)
    }
}
