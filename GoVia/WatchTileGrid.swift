import Foundation

/// Which 2D HD map tiles the watch needs, in metres on a fixed grid (x east, y north of the anchor).
/// Foundation only, so this logic can be compiled and tested without the iOS SDK.
enum WatchTileGrid {
    struct TileKey: Hashable { let i: Int; let j: Int }

    /// Tiles the watch holds: one 2x2 block. Must match the block size, or tiles would replace each other forever.
    static let slotCount = 4
    /// Metres per degree of latitude. Same value as the watch's `slide()` and the map pictures (spherical Mercator);
    /// another value leaves a gap between tiles.
    static let metersPerDegree = 111_320.0
    /// The block is centred on a point this many screen pixels ahead of the rider: the arrow sits low on the screen,
    /// so that is the middle of the visible map.
    static let focusAheadPx = 107.0
    /// Keep the current block until the focus is this far (in tiles) from its middle: no back-and-forth at a border.
    private static let keepWithin = 0.55

    static func key(x: Double, y: Double, tileM: Double) -> TileKey {
        TileKey(i: Int((x / tileM).rounded(.down)), j: Int((y / tileM).rounded(.down)))
    }

    /// South-west tile of the 2x2 block around the focus point.
    static func block(focusX: Double, focusY: Double, tileM: Double, previous: TileKey?) -> TileKey {
        func axis(_ u: Double, _ old: Int?) -> Int {
            if let old, abs(u - Double(old + 1)) <= keepWithin { return old }
            return Int(u.rounded()) - 1
        }
        return TileKey(i: axis(focusX / tileM, previous?.i), j: axis(focusY / tileM, previous?.j))
    }

    static func tiles(in block: TileKey) -> [TileKey] {
        [block, TileKey(i: block.i + 1, j: block.j),
         TileKey(i: block.i, j: block.j + 1), TileKey(i: block.i + 1, j: block.j + 1)]
    }

    /// The next tile to send and the slot it goes to, or nil when the watch already has the whole block.
    /// The rider's own tile goes first, then the one nearest to the focus. Only a slot outside the block is reused.
    static func next(slots: [TileKey?], block: TileKey, rider: TileKey,
                     focusX: Double, focusY: Double, tileM: Double) -> (key: TileKey, slot: Int)? {
        let wanted = tiles(in: block)
        let missing = wanted.filter { !slots.contains($0) }
        func distance(_ k: TileKey) -> Double {
            hypot((Double(k.i) + 0.5) * tileM - focusX, (Double(k.j) + 0.5) * tileM - focusY)
        }
        guard let key = missing.contains(rider) ? rider : missing.min(by: { distance($0) < distance($1) }) else { return nil }
        var slot: Int?
        var farthest = -1.0
        for (n, held) in slots.enumerated() {
            guard let held else { slot = n; break }
            if !wanted.contains(held), distance(held) > farthest { farthest = distance(held); slot = n }
        }
        return slot.map { (key, $0) }
    }
}
