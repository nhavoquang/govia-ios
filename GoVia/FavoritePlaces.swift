import CoreLocation
import Foundation
import SwiftUI

/// A saved Home, Work, or Favourite place stored locally on the iPhone.
struct SavedPlace: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case home
        case work
        case favorite
    }

    var id: UUID = UUID()
    var kind: Kind
    var name: String
    var subtitle: String = ""
    var latitude: Double
    var longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var iconName: String {
        switch kind {
        case .home: return "house.fill"
        case .work: return "briefcase.fill"
        case .favorite: return "star.fill"
        }
    }

    var displayLabel: String {
        switch kind {
        case .home: return L("Nhà", "Home")
        case .work: return L("Công ty", "Work")
        case .favorite: return name
        }
    }

    func toPlace() -> Place {
        Place(name: kind == .favorite ? name : "\(displayLabel) · \(name)",
              detail: subtitle,
              coordinate: coordinate)
    }
}

/// Manages Home, Work, and Favourite destinations in UserDefaults.
@MainActor
final class FavoriteStore: ObservableObject {
    static let shared = FavoriteStore()
    private static let key = "govia.favorites.v1"

    @Published private(set) var items: [SavedPlace] = []

    private init() {
        load()
    }

    var home: SavedPlace? { items.first { $0.kind == .home } }
    var work: SavedPlace? { items.first { $0.kind == .work } }
    var favorites: [SavedPlace] { items.filter { $0.kind == .favorite } }

    func isSavedFavorite(near coord: CLLocationCoordinate2D) -> Bool {
        favorites.contains { distMeters($0.coordinate, coord) < 60 }
    }

    func setPreset(_ kind: SavedPlace.Kind, name: String, subtitle: String = "", coordinate: CLLocationCoordinate2D) {
        items.removeAll { $0.kind == kind }
        let entry = SavedPlace(kind: kind, name: name.isEmpty ? (kind == .home ? L("Nhà", "Home") : L("Công ty", "Work")) : name,
                               subtitle: subtitle, latitude: coordinate.latitude, longitude: coordinate.longitude)
        items.insert(entry, at: 0)
        persist()
    }

    func toggleFavorite(name: String, subtitle: String = "", coordinate: CLLocationCoordinate2D) {
        if let idx = items.firstIndex(where: { $0.kind == .favorite && distMeters($0.coordinate, coordinate) < 60 }) {
            items.remove(at: idx)
        } else {
            let cleanName = name.isEmpty ? L("Địa điểm đã lưu", "Saved place") : name
            items.append(SavedPlace(kind: .favorite, name: cleanName, subtitle: subtitle,
                                    latitude: coordinate.latitude, longitude: coordinate.longitude))
        }
        persist()
    }

    func remove(_ item: SavedPlace) {
        items.removeAll { $0.id == item.id }
        persist()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([SavedPlace].self, from: data) else { return }
        items = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    private func distMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dy = (b.latitude - a.latitude) * 111_320.0
        let dx = (b.longitude - a.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0)
        return hypot(dx, dy)
    }
}

/// Horizontal 1-tap shortcut bar (Home, Work, Favourites) shown below the search bar on the Map.
struct FavoriteShortcutBar: View {
    @ObservedObject var store: FavoriteStore
    var onSelect: (SavedPlace) -> Void
    var onSetupHint: (SavedPlace.Kind) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                presetChip(kind: .home, place: store.home)
                presetChip(kind: .work, place: store.work)
                ForEach(store.favorites) { fav in
                    Button {
                        onSelect(fav)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "star.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.yellow)
                            Text(fav.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            store.remove(fav)
                        } label: {
                            Label(L("Xóa khỏi Yêu thích", "Remove favourite"), systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func presetChip(kind: SavedPlace.Kind, place: SavedPlace?) -> some View {
        let label = kind == .home ? L("Nhà", "Home") : L("Công ty", "Work")
        let icon = kind == .home ? "house.fill" : "briefcase.fill"
        return Button {
            if let place {
                onSelect(place)
            } else {
                onSetupHint(kind)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(place != nil ? Theme.teal : .secondary)
                Text(place != nil ? label : L("+ \(label)", "+ \(label)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(place != nil ? .primary : .secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(place != nil ? Theme.teal.opacity(0.35) : Color.white.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let place {
                Button(role: .destructive) {
                    store.remove(place)
                } label: {
                    Label(L("Xóa địa chỉ \(label)", "Clear \(label)"), systemImage: "trash")
                }
            }
        }
    }
}
