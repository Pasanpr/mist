import Foundation

/// One fog cell: a Web Mercator tile at zoom 20 (≈38 m at the equator, ≈27 m at 45°).
nonisolated struct CellID: Hashable, Sendable, Comparable, CustomStringConvertible {
    static let zoom = 20
    static let maxIndex = UInt32((1 << zoom) - 1)

    let x: UInt32
    let y: UInt32

    init(x: UInt32, y: UInt32) {
        precondition(x <= CellID.maxIndex && y <= CellID.maxIndex, "Cell index out of range")
        self.x = x
        self.y = y
    }

    /// The cell containing `point`. Points on the antimeridian or poles are clamped into the grid.
    init(_ point: GeoPoint) {
        let tile = Mercator.tileCoordinate(point, zoom: CellID.zoom)
        self.init(x: CellID.clamp(tile.x), y: CellID.clamp(tile.y))
    }

    /// Packs `x` and `y` into one value, for use as a storage key.
    var key: UInt64 {
        UInt64(x) << 32 | UInt64(y)
    }

    init(key: UInt64) {
        self.init(x: UInt32(truncatingIfNeeded: key >> 32), y: UInt32(truncatingIfNeeded: key))
    }

    /// The geographic center of the cell.
    var center: GeoPoint {
        Mercator.point(at: SIMD2(Double(x) + 0.5, Double(y) + 0.5), zoom: CellID.zoom)
    }

    /// Ground size of the cell's side, in meters.
    var sideMeters: Double {
        Mercator.metersPerTile(atLatitude: center.latitude, zoom: CellID.zoom)
    }

    var chunk: ChunkID {
        ChunkID(x: x >> ChunkID.shift, y: y >> ChunkID.shift)
    }

    /// Row-major position of this cell inside its chunk (`0..<ChunkID.cellCount`).
    var indexInChunk: UInt16 {
        UInt16((y & ChunkID.mask) << ChunkID.shift | (x & ChunkID.mask))
    }

    static func < (lhs: CellID, rhs: CellID) -> Bool {
        lhs.key < rhs.key
    }

    var description: String { "Cell(\(x), \(y))" }

    /// Converts a fractional tile coordinate component into a valid cell index.
    static func clamp(_ value: Double) -> UInt32 {
        guard value.isFinite else { return 0 }
        return UInt32(min(max(value.rounded(.down), 0), Double(maxIndex)))
    }
}

/// A block of 64 × 64 cells (a zoom-14 tile, ≈2.4 km at the equator): the unit of storage and rendering.
nonisolated struct ChunkID: Hashable, Sendable, Comparable, CustomStringConvertible {
    static let zoom = 14
    static let shift = UInt32(CellID.zoom - zoom)
    static let side = UInt32(1) << shift
    static let mask = side - 1
    static let cellCount = Int(side * side)

    let x: UInt32
    let y: UInt32

    /// Packs `x` and `y` into one signed value (SwiftData-friendly storage key).
    var key: Int64 {
        Int64(bitPattern: UInt64(x) << 32 | UInt64(y))
    }

    init(x: UInt32, y: UInt32) {
        self.x = x
        self.y = y
    }

    init(key: Int64) {
        let bits = UInt64(bitPattern: key)
        self.init(x: UInt32(truncatingIfNeeded: bits >> 32), y: UInt32(truncatingIfNeeded: bits))
    }

    /// The cell at row-major `index` within this chunk.
    func cell(atIndex index: UInt16) -> CellID {
        precondition(Int(index) < ChunkID.cellCount, "Index outside chunk")
        let i = UInt32(index)
        return CellID(x: x << ChunkID.shift | (i & ChunkID.mask), y: y << ChunkID.shift | (i >> ChunkID.shift))
    }

    static func < (lhs: ChunkID, rhs: ChunkID) -> Bool {
        lhs.key < rhs.key
    }

    var description: String { "Chunk(\(x), \(y))" }
}
