import Foundation

/// Web Mercator ("slippy map") projection helpers.
///
/// Tile coordinates are fractional: at zoom `z` the world spans `0..<2^z` on both axes,
/// with `y` growing southwards. Integer parts identify a tile; at `CellID.zoom` they identify a cell.
nonisolated enum Mercator {
    /// Latitudes beyond this are outside the Web Mercator square.
    static let maxLatitude = 85.051_128_779_806_59
    /// Equatorial circumference in meters (WGS84 semi-major axis × 2π).
    static let earthCircumference = 40_075_016.685_578_49

    static func tileCount(zoom: Int) -> Double {
        Double(1 << zoom)
    }

    /// Fractional tile coordinate of `point` at `zoom`.
    static func tileCoordinate(_ point: GeoPoint, zoom: Int) -> SIMD2<Double> {
        let n = tileCount(zoom: zoom)
        let lat = min(max(point.latitude, -maxLatitude), maxLatitude) * .pi / 180
        let x = (point.longitude + 180) / 360 * n
        let y = (1 - asinh(tan(lat)) / .pi) / 2 * n
        return SIMD2(x, y)
    }

    /// Geographic point at a fractional tile coordinate.
    static func point(at tile: SIMD2<Double>, zoom: Int) -> GeoPoint {
        let n = tileCount(zoom: zoom)
        let longitude = tile.x / n * 360 - 180
        let latitude = atan(sinh(.pi * (1 - 2 * tile.y / n))) * 180 / .pi
        return GeoPoint(latitude: latitude, longitude: longitude)
    }

    /// Ground size of one tile side, in meters, at `latitude`.
    static func metersPerTile(atLatitude latitude: Double, zoom: Int) -> Double {
        earthCircumference * cos(latitude * .pi / 180) / tileCount(zoom: zoom)
    }
}
