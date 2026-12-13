import Foundation

nonisolated struct TrackPoint: Hashable, Sendable {
    var coordinate: GeoPoint
    var timestamp: Date
}

/// A stretch of movement at one tier, already filtered and classified (by `SampleProcessor`, M2).
nonisolated struct TrackSegment: Sendable {
    var tier: Tier
    var points: [TrackPoint]
    var trust: UInt8 = Trust.full
}

/// Marks the cells a segment reveals (ARCHITECTURE.md §7).
nonisolated struct RevealEngine: Sendable {
    var config: MistConfig

    init(config: MistConfig = .standard) {
        self.config = config
    }

    /// Records the segment in `map`. Returns the number of cells touched.
    @discardableResult
    func reveal(_ segment: TrackSegment, into map: inout FogMap) -> Int {
        let touched = cells(for: segment)
        record(touched, from: segment, into: &map)
        return touched.count
    }

    /// Records cells already computed by `cells(for:)`, e.g. after loading the chunks they live in.
    func record(_ touched: [CellID: Date], from segment: TrackSegment, into map: inout FogMap) {
        for (cell, date) in touched {
            map.update(cell) {
                $0.recordVisit(tier: segment.tier, at: date, trust: segment.trust, debounce: config.visitDebounce)
            }
        }
    }

    /// Every cell the segment reveals, with the latest time it was touched.
    ///
    /// Each cell appears once, so one pass along a path counts as one visit even if the path loops.
    func cells(for segment: TrackSegment) -> [CellID: Date] {
        let radius = config.sightRadiusMeters[segment.tier]
        let maxGap = config.maxGapMeters[segment.tier]
        var result: [CellID: Date] = [:]

        func mark(_ cells: Set<CellID>, at date: Date) {
            for cell in cells where (result[cell].map { $0 < date } ?? true) {
                result[cell] = date
            }
        }

        let points = segment.points
        if points.count == 1, let only = points.first {
            mark(Rasterizer.cells(around: only.coordinate, radius: radius), at: only.timestamp)
        }
        for (p, q) in zip(points, points.dropFirst()) {
            if p.coordinate.distance(to: q.coordinate) <= maxGap {
                let cells = Rasterizer.cells(from: p.coordinate, to: q.coordinate, radius: radius)
                mark(cells, at: max(p.timestamp, q.timestamp))
            } else {
                mark(Rasterizer.cells(around: p.coordinate, radius: radius), at: p.timestamp)
                mark(Rasterizer.cells(around: q.coordinate, radius: radius), at: q.timestamp)
            }
        }
        return result
    }
}
