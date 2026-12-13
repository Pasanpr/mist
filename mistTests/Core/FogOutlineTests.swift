import Testing
@testable import mist

@Suite("FogOutline")
struct FogOutlineTests {
    typealias Corner = FogOutline.Corner

    /// Cells from rows of text: "#" is clear, anything else fogged. Offset away from 0 so the
    /// fog around the edges is representable.
    func cells(_ rows: [String]) -> Set<CellID> {
        var result = Set<CellID>()
        for (y, row) in rows.enumerated() {
            for (x, char) in row.enumerated() where char == "#" {
                result.insert(CellID(x: UInt32(x + 100), y: UInt32(y + 100)))
            }
        }
        return result
    }

    @Test func noClearCellsMeansNoHoles() {
        #expect(FogOutline(clear: []) == FogOutline())
    }

    @Test func singleCellIsOneSquareHole() {
        let outline = FogOutline(clear: cells(["#"]))
        #expect(outline.islands.isEmpty)
        #expect(outline.worldHoles.count == 1)
        #expect(Set(outline.worldHoles[0]) == [Corner(x: 100, y: 100), Corner(x: 101, y: 100),
                                                Corner(x: 101, y: 101), Corner(x: 100, y: 101)])
    }

    @Test func straightRunsCollapseToCorners() {
        let outline = FogOutline(clear: cells(["####", "#..."]))
        #expect(outline.worldHoles.count == 1)
        #expect(outline.worldHoles[0].count == 6)  // an L shape
        #expect(abs(FogOutline.signedArea(outline.worldHoles[0])) == 5)
    }

    @Test func fogPocketInsideClearRingIsAnIsland() {
        let outline = FogOutline(clear: cells(["###", "#.#", "###"]))
        #expect(outline.worldHoles.count == 1)
        #expect(outline.islands.count == 1)
        #expect(outline.islands[0].holes.isEmpty)
        #expect(abs(FogOutline.signedArea(outline.islands[0].ring)) == 1)
    }

    @Test func clearPatchInsideFogPocketIsAHoleInTheIsland() {
        let outline = FogOutline(clear: cells([
            "#####",
            "#...#",
            "#.#.#",
            "#...#",
            "#####",
        ]))
        #expect(outline.worldHoles.count == 1)
        #expect(outline.islands.count == 1)
        #expect(outline.islands[0].holes.count == 1)
        #expect(abs(FogOutline.signedArea(outline.islands[0].holes[0])) == 1)
    }

    @Test func diagonalNeighboursStaySeparate() {
        let outline = FogOutline(clear: cells(["#.", ".#"]))
        #expect(outline.worldHoles.count == 2)
        #expect(outline.islands.isEmpty)
        #expect(outline.worldHoles.allSatisfy { abs(FogOutline.signedArea($0)) == 1 })
    }

    @Test func separateAreasAreSeparateHoles() {
        let outline = FogOutline(clear: cells(["##..##"]))
        #expect(outline.worldHoles.count == 2)
    }

    @Test func holeAreasAddUpToTheClearCells() {
        let rows = [".##.#", "####.", "#..##", ".##.#"]
        let clear = cells(rows)
        let outline = FogOutline(clear: clear)
        let holes = outline.worldHoles.map { abs(FogOutline.signedArea($0)) }.reduce(0, +)
        let islands = outline.islands.map { island in
            abs(FogOutline.signedArea(island.ring)) - island.holes.map { abs(FogOutline.signedArea($0)) }.reduce(0, +)
        }.reduce(0, +)
        #expect(holes - islands == Double(clear.count))
    }
}
