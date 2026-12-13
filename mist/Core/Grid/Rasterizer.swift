import Foundation

/// Turns movement into the set of cells it reveals.
///
/// A cell is revealed by a path segment when either
/// - its center is within `radius` meters of the segment (the "sight" capsule), or
/// - the segment passes through the cell itself,
/// so small radii never leave holes along the path.
///
/// Work happens in zoom-20 tile space, where one unit is one cell. Web Mercator is conformal, so
/// distances are locally isotropic; meters are converted to cells using the segment's mid latitude.
/// Segments crossing the antimeridian are not handled (they would sweep the whole world).
nonisolated enum Rasterizer {
    static func cells(around point: GeoPoint, radius: Double) -> Set<CellID> {
        cells(from: point, to: point, radius: radius)
    }

    static func cells(from a: GeoPoint, to b: GeoPoint, radius: Double) -> Set<CellID> {
        let zoom = CellID.zoom
        let ta = Mercator.tileCoordinate(a, zoom: zoom)
        let tb = Mercator.tileCoordinate(b, zoom: zoom)
        let midLatitude = (a.latitude + b.latitude) / 2
        let r = max(radius, 0) / Mercator.metersPerTile(atLatitude: midLatitude, zoom: zoom)

        // Long or diagonal segments have huge bounding boxes. Split them into short pieces so the
        // work stays proportional to the area actually covered.
        let length = distance(ta, tb)
        let pieceLength = max(4 * r, 8)
        let pieceCount = max(1, Int((length / pieceLength).rounded(.up)))

        var result = Set<CellID>()
        for i in 0..<pieceCount {
            let pa = ta + (tb - ta) * (Double(i) / Double(pieceCount))
            let pb = ta + (tb - ta) * (Double(i + 1) / Double(pieceCount))
            let lo = pointwiseMin(pa, pb) - r
            let hi = pointwiseMax(pa, pb) + r
            let x0 = CellID.clamp(lo.x), x1 = CellID.clamp(hi.x)
            let y0 = CellID.clamp(lo.y), y1 = CellID.clamp(hi.y)
            for y in y0...y1 {
                for x in x0...x1 {
                    let corner = SIMD2(Double(x), Double(y))
                    let center = corner + 0.5
                    if distance(from: center, toSegment: pa, pb) <= r
                        || segment(pa, pb, intersectsBoxFrom: corner, to: corner + 1) {
                        result.insert(CellID(x: x, y: y))
                    }
                }
            }
        }
        return result
    }

    // MARK: - Geometry

    static func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = b - a
        return (d * d).sum().squareRoot()
    }

    static func distance(from p: SIMD2<Double>, toSegment a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let ab = b - a
        let lengthSquared = (ab * ab).sum()
        let t = lengthSquared == 0 ? 0 : min(max(((p - a) * ab).sum() / lengthSquared, 0), 1)
        return distance(p, a + ab * t)
    }

    /// Liang–Barsky clip test of segment `a→b` against the box `lo...hi`.
    static func segment(_ a: SIMD2<Double>, _ b: SIMD2<Double>,
                        intersectsBoxFrom lo: SIMD2<Double>, to hi: SIMD2<Double>) -> Bool {
        let d = b - a
        var t0 = 0.0
        var t1 = 1.0
        for axis in 0..<2 {
            for (p, q) in [(-d[axis], a[axis] - lo[axis]), (d[axis], hi[axis] - a[axis])] {
                if p == 0 {
                    if q < 0 { return false }
                } else {
                    let ratio = q / p
                    if p < 0 { t0 = max(t0, ratio) } else { t1 = min(t1, ratio) }
                    if t0 > t1 { return false }
                }
            }
        }
        return true
    }
}
