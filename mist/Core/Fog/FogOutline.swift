import Foundation

/// The fogged area as polygons, traced from the set of cleared cells. Used to hide 3D buildings
/// and trees that would otherwise stick up through the fog on a tilted map.
///
/// Coordinates are cell corners at `CellID.zoom` (cell `(x, y)` spans `x...x+1`, `y...y+1`, y down).
nonisolated struct FogOutline: Equatable, Sendable {
    struct Corner: Hashable, Sendable {
        var x: Int
        var y: Int
    }

    /// A fogged area surrounded by cleared ground, with any cleared patches inside it.
    struct Island: Equatable, Sendable {
        var ring: [Corner]
        var holes: [[Corner]]
    }

    /// Cleared areas cut out of the fog that covers the rest of the world.
    var worldHoles: [[Corner]]
    /// Fogged pockets enclosed by cleared ground.
    var islands: [Island]

    init(worldHoles: [[Corner]] = [], islands: [Island] = []) {
        self.worldHoles = worldHoles
        self.islands = islands
    }

    /// Traces the outline of `clear`. Cells that touch only at a corner are separate areas.
    init(clear: Set<CellID>) {
        let loops = FogOutline.traceLoops(clear)
        // Clear areas' outer edges run clockwise on screen (positive area with y down); the edges
        // of fogged pockets inside them run the other way.
        var holes: [(ring: [Corner], inside: SIMD2<Double>)] = []
        var islands: [Island] = []
        for loop in loops {
            if FogOutline.signedArea(loop.ring) > 0 {
                holes.append((loop.ring, loop.inside))
            } else {
                islands.append(Island(ring: loop.ring, holes: []))
            }
        }
        // Each cleared area is a hole in the smallest fogged area around it.
        let islandAreas = islands.map { abs(FogOutline.signedArea($0.ring)) }
        var worldHoles: [[Corner]] = []
        for hole in holes {
            var best: Int?
            for (index, island) in islands.enumerated()
            where FogOutline.contains(island.ring, hole.inside)
                && islandAreas[index] < best.map({ islandAreas[$0] }) ?? .infinity {
                best = index
            }
            if let best {
                islands[best].holes.append(hole.ring)
            } else {
                worldHoles.append(hole.ring)
            }
        }
        self.init(worldHoles: worldHoles, islands: islands)
    }

    // MARK: Tracing

    private struct Loop {
        var ring: [Corner]
        /// A point inside the clear area on the loop's right-hand side.
        var inside: SIMD2<Double>
    }

    /// Follows cell edges between clear and fogged cells into closed loops, clear on the right.
    private static func traceLoops(_ clear: Set<CellID>) -> [Loop] {
        func isClear(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && clear.contains(CellID(x: UInt32(x), y: UInt32(y)))
        }
        // Outgoing edges per corner, walking clockwise around each clear cell (y down).
        var outgoing: [Corner: [Corner]] = [:]
        for cell in clear {
            let x = Int(cell.x), y = Int(cell.y)
            let tl = Corner(x: x, y: y), tr = Corner(x: x + 1, y: y)
            let br = Corner(x: x + 1, y: y + 1), bl = Corner(x: x, y: y + 1)
            if !isClear(x, y - 1) { outgoing[tl, default: []].append(tr) }
            if !isClear(x + 1, y) { outgoing[tr, default: []].append(br) }
            if !isClear(x, y + 1) { outgoing[br, default: []].append(bl) }
            if !isClear(x - 1, y) { outgoing[bl, default: []].append(tl) }
        }

        var loops: [Loop] = []
        // Deterministic start order, so output doesn't depend on set ordering.
        for start in outgoing.keys.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
            while let next = outgoing[start]?.first {
                var ring = [start]
                var from = start, to = next
                take(from, to, &outgoing)
                let inside = SIMD2(Double(from.x + to.x) / 2 - Double(to.y - from.y) / 2,
                                   Double(from.y + to.y) / 2 + Double(to.x - from.x) / 2)
                while to != start {
                    ring.append(to)
                    let heading = (to.x - from.x, to.y - from.y)
                    guard let choice = outgoing[to]?.min(by: {
                        turnRank(heading, ($0.x - to.x, $0.y - to.y)) < turnRank(heading, ($1.x - to.x, $1.y - to.y))
                    }) else { break }
                    from = to
                    to = choice
                    take(from, to, &outgoing)
                }
                loops.append(Loop(ring: simplify(ring), inside: inside))
            }
        }
        return loops
    }

    private static func take(_ from: Corner, _ to: Corner, _ outgoing: inout [Corner: [Corner]]) {
        outgoing[from]?.removeAll { $0 == to }
        if outgoing[from]?.isEmpty == true { outgoing[from] = nil }
    }

    /// Prefer turning right (clockwise on screen), then straight, then left. Turning right at a
    /// corner shared by two diagonal clear cells keeps them as separate loops.
    private static func turnRank(_ heading: (Int, Int), _ next: (Int, Int)) -> Int {
        let cross = heading.0 * next.1 - heading.1 * next.0
        if cross > 0 { return 0 }           // right turn on a y-down screen
        if cross == 0 { return 1 }          // straight
        return 2
    }

    /// Drops corners in the middle of straight runs.
    private static func simplify(_ ring: [Corner]) -> [Corner] {
        guard ring.count > 3 else { return ring }
        var result: [Corner] = []
        for i in ring.indices {
            let prev = ring[(i + ring.count - 1) % ring.count], here = ring[i], next = ring[(i + 1) % ring.count]
            let cross = (here.x - prev.x) * (next.y - here.y) - (here.y - prev.y) * (next.x - here.x)
            if cross != 0 { result.append(here) }
        }
        return result
    }

    // MARK: Geometry

    /// Shoelace area; positive for clockwise-on-screen rings (y down).
    static func signedArea(_ ring: [Corner]) -> Double {
        var sum = 0
        for i in ring.indices {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            sum += a.x * b.y - b.x * a.y
        }
        return Double(sum) / 2
    }

    static func contains(_ ring: [Corner], _ point: SIMD2<Double>) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let a = SIMD2(Double(ring[i].x), Double(ring[i].y))
            let b = SIMD2(Double(ring[j].x), Double(ring[j].y))
            if (a.y > point.y) != (b.y > point.y),
               point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }
}
