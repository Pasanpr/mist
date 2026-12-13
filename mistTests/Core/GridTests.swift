import Foundation
import Testing
@testable import mist

struct GridTests {
    @Test func nullIslandIsAtTheGridCenter() {
        let cell = CellID(Places.nullIsland)
        #expect(cell.x == 524_288)
        #expect(cell.y == 524_288)
    }

    @Test func extremesClampIntoTheGrid() {
        let northEast = CellID(GeoPoint(latitude: 89.9, longitude: 180))
        #expect(northEast.x == CellID.maxIndex)
        #expect(northEast.y == 0)

        let southWest = CellID(GeoPoint(latitude: -89.9, longitude: -180))
        #expect(southWest.x == 0)
        #expect(southWest.y == CellID.maxIndex)
    }

    @Test(arguments: [Places.cnTower, Places.empireState, Places.sydneyOperaHouse, Places.nullIsland])
    func cellCenterMapsBackToTheSameCell(point: GeoPoint) {
        let cell = CellID(point)
        #expect(CellID(cell.center) == cell)
        #expect(cell.center.distance(to: point) < cell.sideMeters)
    }

    @Test func cellSizeShrinksWithLatitude() {
        #expect(isClose(CellID(Places.nullIsland).sideMeters, 38.22, tolerance: 0.01))
        #expect(isClose(CellID(Places.cnTower).sideMeters, 27.66, tolerance: 0.05))
    }

    @Test func keysRoundTrip() {
        let cell = CellID(Places.sydneyOperaHouse)
        #expect(CellID(key: cell.key) == cell)
        #expect(ChunkID(key: cell.chunk.key) == cell.chunk)
    }

    @Test func chunkIndexRoundTrips() {
        let cell = CellID(Places.cnTower)
        #expect(cell.chunk.cell(atIndex: cell.indexInChunk) == cell)

        let chunk = cell.chunk
        let first = chunk.cell(atIndex: 0)
        let last = chunk.cell(atIndex: UInt16(ChunkID.cellCount - 1))
        #expect(first.x == chunk.x << 6 && first.y == chunk.y << 6)
        #expect(last.x == first.x + 63 && last.y == first.y + 63)
        #expect(first.chunk == chunk && last.chunk == chunk)
    }

    @Test func haversineDistance() {
        let km = Places.cnTower.distance(to: Places.empireState) / 1000
        #expect((545...553).contains(km))
        #expect(Places.cnTower.distance(to: Places.cnTower) == 0)
    }
}

struct RasterizerTests {
    let origin = Places.cnTower

    @Test func circleRevealsCellsWithinTheRadius() {
        let cells = Rasterizer.cells(around: origin, radius: 40)
        #expect((4...12).contains(cells.count))
        #expect(cells.contains(CellID(origin)))
        for cell in cells {
            #expect(cell.center.distance(to: origin) <= 41)
        }
    }

    @Test func zeroLengthSegmentIsACircle() {
        #expect(Rasterizer.cells(from: origin, to: origin, radius: 40) == Rasterizer.cells(around: origin, radius: 40))
    }

    @Test func lineRevealsACorridor() {
        let end = origin.offset(east: 1_000)
        let cells = Rasterizer.cells(from: origin, to: end, radius: 40)

        // Corridor area / cell area ≈ (1000 × 80 + π × 40²) / 27.66² ≈ 111
        #expect((85...140).contains(cells.count))

        let path = origin.samples(to: end, every: 10)
        for point in path {
            #expect(cells.contains(CellID(point)), "Hole in the corridor at \(point)")
        }
        for cell in cells {
            let nearest = path.map { cell.center.distance(to: $0) }.min()!
            #expect(nearest <= 46, "\(cell) is \(nearest) m from the path")
        }
    }

    @Test func narrowRadiusLeavesNoHoles() {
        // A 15 m radius is smaller than half a cell, so this relies on the pass-through rule.
        let end = origin.offset(east: 1_400, north: 1_400)
        let cells = Rasterizer.cells(from: origin, to: end, radius: 15)
        for point in origin.samples(to: end, every: 5) {
            #expect(cells.contains(CellID(point)), "Hole at \(point)")
        }
    }

    @Test func longSegmentsStayProportionalToLength() {
        let cells = Rasterizer.cells(from: origin, to: origin.offset(east: 50_000), radius: 15)
        // At least one cell per column (50 km / 27.66 m ≈ 1,808), at most a few rows.
        #expect((1_800...4_000).contains(cells.count))
    }

    @Test func segmentBoxIntersection() {
        let lo = SIMD2<Double>(0, 0), hi = SIMD2<Double>(1, 1)
        #expect(Rasterizer.segment(SIMD2(-1, 0.5), SIMD2(2, 0.5), intersectsBoxFrom: lo, to: hi))
        #expect(Rasterizer.segment(SIMD2(0.5, 0.5), SIMD2(0.6, 0.6), intersectsBoxFrom: lo, to: hi))
        #expect(!Rasterizer.segment(SIMD2(-1, 2), SIMD2(2, 2), intersectsBoxFrom: lo, to: hi))
        #expect(!Rasterizer.segment(SIMD2(-1, 0), SIMD2(0, -1), intersectsBoxFrom: lo, to: hi))
        #expect(Rasterizer.segment(SIMD2(-1, 0), SIMD2(2, 3), intersectsBoxFrom: lo, to: hi))
    }
}
