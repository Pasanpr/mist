import CoreGraphics
import Foundation
import Testing
@testable import mist

struct FogTileRendererTests {
    let renderer = FogTileRenderer()
    let visitDay: UInt16 = 9_000
    var fresh: FogClarity { FogClarity(today: Double(visitDay)) }
    var fogAlpha: Int { Int((renderer.fogColor.alpha * 255).rounded()) }

    /// A zoom-17 tile (8 × 8 cells, 64 px per cell) containing the CN Tower.
    var tile: TilePath { tilePath(containing: CellID(Places.cnTower), zoom: 17) }

    func tilePath(containing cell: CellID, zoom: Int) -> TilePath {
        let shift = CellID.zoom - zoom
        return TilePath(x: Int(cell.x) >> shift, y: Int(cell.y) >> shift, z: zoom)
    }

    /// Chunks holding the given cells, each walked on `visitDay`.
    func chunks(with cells: [CellID]) -> [FogChunk] {
        var map = FogMap()
        for cell in cells {
            map.update(cell) { state in
                state.lastVisitDay = SIMD4(0, 0, visitDay, 0)
                state.firstVisitDay = visitDay
                state.visitCount = 1
            }
        }
        return Array(map.chunks.values)
    }

    /// A 3 × 3 block around `center`, so the middle stays clear after blurring.
    func block(around center: CellID) -> [CellID] {
        (-1...1).flatMap { dy in (-1...1).map { dx in
            CellID(x: UInt32(Int(center.x) + dx), y: UInt32(Int(center.y) + dy))
        } }
    }

    /// Pixel position of a cell's center within `tile`, y-down.
    func pixel(of cell: CellID, in tile: TilePath) -> (x: Int, y: Int) {
        let cellsPerSide = FogTileRenderer.cellsPerSide(zoom: tile.z)
        let cellPixels = Double(FogTileRenderer.tilePixels) / cellsPerSide
        return (Int((Double(cell.x) - Double(tile.x) * cellsPerSide + 0.5) * cellPixels),
                Int((Double(cell.y) - Double(tile.y) * cellsPerSide + 0.5) * cellPixels))
    }

    @Test func tilesWithNothingRevealedAreThickTexturedFog() throws {
        let image = try #require(renderer.render(tile, chunks: [], clarity: fresh))
        let pixels = try Pixels(image)
        #expect(image.width == FogTileRenderer.tilePixels)
        var alphas: [Int] = [], reds: [Int] = []
        for y in stride(from: 0, to: 512, by: 16) {
            for x in stride(from: 0, to: 512, by: 16) {
                alphas.append(pixels.alpha(at: x, y))
                reds.append(pixels.red(at: x, y))
            }
        }
        // Thick everywhere, but not flat: the cloud texture shows through.
        #expect(alphas.min()! >= fogAlpha * 3 / 4, "thinnest fog \(alphas.min()!)")
        #expect(alphas.max()! <= fogAlpha + 1)
        #expect(reds.max()! - reds.min()! > 15, "no texture: \(reds.min()!)–\(reds.max()!)")
    }

    @Test func cloudsLineUpAcrossTiles() throws {
        let right = TilePath(x: tile.x + 1, y: tile.y, z: tile.z)
        let a = try Pixels(try #require(renderer.render(tile, chunks: [], clarity: fresh)))
        let b = try Pixels(try #require(renderer.render(right, chunks: [], clarity: fresh)))
        for y in stride(from: 0, to: 512, by: 32) {
            #expect(abs(a.red(at: 511, y) - b.red(at: 0, y)) <= 6, "cloud seam at y=\(y)")
        }
    }

    @Test func revealedCellsAreClearWithSoftEdges() throws {
        let center = CellID(Places.cnTower)
        let image = try #require(renderer.render(tile, chunks: chunks(with: block(around: center)), clarity: fresh))
        let pixels = try Pixels(image)
        let p = pixel(of: center, in: tile)

        #expect(pixels.alpha(at: p.x, p.y) < 20)
        // Soft edge: partway out from the block, the fog is partial rather than a hard step.
        let edge = pixels.alpha(at: min(p.x + 96, 511), p.y)
        #expect(edge > 20 && edge < fogAlpha - 20, "edge alpha \(edge)")
        // A far corner of the tile stays fogged unless the block happens to be there.
        let far = (x: p.x < 256 ? 511 : 0, y: p.y < 256 ? 511 : 0)
        #expect(pixels.alpha(at: far.x, far.y) >= fogAlpha * 3 / 4)
    }

    @Test func decayingCellsAreHazy() throws {
        let center = CellID(Places.cnTower)
        // Foot = 730 days with no home; 80% through its life clarity is 0.5.
        let hazy = FogClarity(today: Double(visitDay) + 584)
        let image = try #require(renderer.render(tile, chunks: chunks(with: block(around: center)), clarity: hazy))
        let p = pixel(of: center, in: tile)
        let pixels = try Pixels(image)
        // Haze breaks into thin cloud: patchy, but about half as thick as fog on average.
        var total = 0, count = 0
        for y in stride(from: p.y - 30, through: p.y + 30, by: 4) {
            for x in stride(from: p.x - 30, through: p.x + 30, by: 4) {
                total += pixels.alpha(at: x, y)
                count += 1
            }
        }
        let mean = total / count
        #expect(mean > fogAlpha / 5 && mean < fogAlpha * 4 / 5, "mean alpha \(mean)")
    }

    @Test func neighbouringTilesMeetWithoutASeam() throws {
        // A block straddling the boundary between two zoom-17 tiles.
        let left = tile
        let edgeCell = CellID(x: UInt32((left.x + 1) * 8 - 1), y: UInt32(left.y * 8 + 4))
        let right = TilePath(x: left.x + 1, y: left.y, z: 17)
        let data = chunks(with: block(around: edgeCell))

        let leftPixels = try Pixels(try #require(renderer.render(left, chunks: data, clarity: fresh)))
        let rightPixels = try Pixels(try #require(renderer.render(right, chunks: data, clarity: fresh)))
        for y in stride(from: 160, through: 400, by: 40) {
            let a = leftPixels.alpha(at: 511, y)
            let b = rightPixels.alpha(at: 0, y)
            #expect(abs(a - b) <= 6, "seam at y=\(y): \(a) vs \(b)")
        }
    }

    @Test func lowZoomTilesStillShowSmallReveals() throws {
        // At zoom 12 a cell is 2 px; a single walked block should still be visible.
        let center = CellID(Places.cnTower)
        let lowTile = tilePath(containing: center, zoom: 12)
        let image = try #require(renderer.render(lowTile, chunks: chunks(with: block(around: center)), clarity: fresh))
        let p = pixel(of: center, in: lowTile)
        #expect(try Pixels(image).alpha(at: p.x, p.y) < fogAlpha - 60)
    }

    @Test func chunkRangeIncludesTheBlurMargin() {
        // A zoom-14 tile is exactly one chunk; the margin reaches into its neighbours.
        let chunk = CellID(Places.cnTower).chunk
        let range = renderer.chunkRange(for: TilePath(x: Int(chunk.x), y: Int(chunk.y), z: 14))
        #expect(range.x == chunk.x - 1...chunk.x + 1)
        #expect(range.y == chunk.y - 1...chunk.y + 1)
    }

    @Test func pngEncodingWorks() throws {
        let data = try #require(renderer.renderPNG(tile, chunks: [], clarity: fresh))
        #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }
}

/// Reads pixels from a rendered tile (y-down, straight 0–255 alpha).
struct Pixels {
    let width: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) throws {
        width = image.width
        var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw CocoaError(.coderInvalidValue) }
        bytes = buffer
    }

    func alpha(at x: Int, _ y: Int) -> Int {
        Int(bytes[(y * width + x) * 4 + 3])
    }

    /// Premultiplied red.
    func red(at x: Int, _ y: Int) -> Int {
        Int(bytes[(y * width + x) * 4])
    }
}
