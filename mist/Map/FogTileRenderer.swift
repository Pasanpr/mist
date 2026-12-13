import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A Web Mercator tile address (the same scheme as map tiles everywhere: MapKit, Mapbox, MapLibre).
nonisolated struct TilePath: Hashable, Sendable, CustomStringConvertible {
    var x: Int
    var y: Int
    var z: Int

    var description: String { "\(z)/\(x)/\(y)" }
}

/// Draws fog for one map tile (ARCHITECTURE.md §8).
///
/// 1. Paint a grayscale *clarity mask*: black = fog, white = clear, gray = hazing over.
///    Each revealed cell is a square, painted with its current clarity.
/// 2. Blur the mask so cell edges (and stair-steps along diagonal paths) melt into soft shapes.
/// 3. Shade the fog through it, pixel by pixel: cloud texture from world-anchored noise, edges
///    that break up into wisps, a brighter rim, and a faint shadow cast onto the cleared ground.
///
/// The mask is painted with a margin of neighbouring cells so the blur is seamless across tiles.
/// This produces plain tile images, independent of which map SDK displays them.
nonisolated struct FogTileRenderer: Sendable {
    /// Rendered tile size in pixels (256-point tiles at 2× scale).
    static let tilePixels = 512

    struct FogColor: Sendable, Equatable {
        var red, green, blue, alpha: Double
    }

    var fogColor = FogColor(red: 0.55, green: 0.59, blue: 0.66, alpha: 0.92)
    /// Blur radius as a fraction of a cell, clamped to `blurPixelRange`.
    var blurCells = 0.6
    var blurPixelRange: ClosedRange<Double> = 1.5...28
    /// How far cloud texture pushes fog edges in and out (0 = smooth blur, 1 = very ragged).
    var wispiness = 0.55
    /// Darkness of the shadow the fog casts on cleared ground.
    var shadowOpacity = 0.22

    // MARK: Geometry

    /// Cells along one side of a tile at `z` (2^(20−z); fractional above zoom 20).
    static func cellsPerSide(zoom z: Int) -> Double {
        pow(2, Double(CellID.zoom - z))
    }

    func blurSigma(zoom z: Int) -> Double {
        let cellPixels = Double(FogTileRenderer.tilePixels) / FogTileRenderer.cellsPerSide(zoom: z)
        return min(max(cellPixels * blurCells, blurPixelRange.lowerBound), blurPixelRange.upperBound)
    }

    /// Pixels painted around the tile so the blur has real neighbours to draw from.
    func marginPixels(zoom z: Int) -> Int {
        Int((blurSigma(zoom: z) * 3).rounded(.up))
    }

    /// The chunks whose cells can affect this tile (the tile plus its blur margin).
    func chunkRange(for tile: TilePath) -> (x: ClosedRange<UInt32>, y: ClosedRange<UInt32>) {
        let cellsPerSide = FogTileRenderer.cellsPerSide(zoom: tile.z)
        let cellPixels = Double(FogTileRenderer.tilePixels) / cellsPerSide
        let marginCells = Double(marginPixels(zoom: tile.z)) / cellPixels + 1
        let minX = Double(tile.x) * cellsPerSide - marginCells
        let minY = Double(tile.y) * cellsPerSide - marginCells
        let maxX = Double(tile.x + 1) * cellsPerSide + marginCells
        let maxY = Double(tile.y + 1) * cellsPerSide + marginCells
        func chunk(_ cell: Double) -> UInt32 {
            UInt32(Double(CellID.clamp(cell)) / Double(ChunkID.side))
        }
        return (chunk(minX)...chunk(maxX), chunk(minY)...chunk(maxY))
    }

    // MARK: Rendering

    /// Renders the tile. `chunks` should cover `chunkRange(for:)`; extra chunks are ignored.
    func render(_ tile: TilePath, chunks: [FogChunk], clarity: FogClarity) -> CGImage? {
        let size = FogTileRenderer.tilePixels
        let margin = marginPixels(zoom: tile.z)
        let canvas = size + 2 * margin
        let cellsPerSide = FogTileRenderer.cellsPerSide(zoom: tile.z)
        let cellPixels = Double(size) / cellsPerSide
        let originX = Double(tile.x) * cellsPerSide
        let originY = Double(tile.y) * cellsPerSide

        // Collect visible cells with their clarity, faintest first so clearer cells win overlaps
        // (at low zoom many cells share a pixel).
        var painted: [(rect: CGRect, clarity: Double)] = []
        for chunk in chunks {
            for (cell, state) in chunk.storedCells {
                let value = clarity.clarity(of: state, at: cell)
                guard value > 0.001 else { continue }
                var rect = CGRect(
                    x: (Double(cell.x) - originX) * cellPixels + Double(margin),
                    // Core Graphics is y-up; tiles are y-down.
                    y: Double(canvas) - ((Double(cell.y) - originY + 1) * cellPixels + Double(margin)),
                    width: cellPixels, height: cellPixels
                )
                if rect.width < 1 { rect = rect.insetBy(dx: (rect.width - 1) / 2, dy: (rect.height - 1) / 2) }
                guard rect.intersects(CGRect(x: 0, y: 0, width: canvas, height: canvas)) else { continue }
                painted.append((rect, value))
            }
        }
        guard !painted.isEmpty else { return shade(tile, mask: nil, canvas: canvas, margin: margin, sigma: 0) }
        painted.sort { $0.clarity < $1.clarity }

        let sigma = blurSigma(zoom: tile.z)
        guard let mask = paintMask(painted, canvas: canvas),
              let blurred = blur(mask, canvas: canvas, sigma: sigma)
        else { return nil }
        return shade(tile, mask: blurred, canvas: canvas, margin: margin, sigma: sigma)
    }

    func renderPNG(_ tile: TilePath, chunks: [FogChunk], clarity: FogClarity) -> Data? {
        render(tile, chunks: chunks, clarity: clarity).flatMap(FogTileRenderer.png)
    }

    // MARK: Steps

    private func paintMask(_ cells: [(rect: CGRect, clarity: Double)], canvas: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: canvas, height: canvas, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: canvas, height: canvas))
        for cell in cells {
            context.setFillColor(gray: cell.clarity, alpha: 1)
            context.fill(cell.rect)
        }
        return context.makeImage()
    }

    /// The blurred mask as bytes (row 0 at the top), 0 = fog, 255 = clear.
    private func blur(_ mask: CGImage, canvas: Int, sigma: Double) -> [UInt8]? {
        let full = CGRect(x: 0, y: 0, width: canvas, height: canvas)
        let blurred = CIImage(cgImage: mask)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .cropped(to: full)
        guard let image = FogTileRenderer.context.createCGImage(blurred, from: full, format: .L8, colorSpace: FogTileRenderer.gray)
        else { return nil }
        var bytes = [UInt8](repeating: 0, count: canvas * canvas)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: canvas, height: canvas, bitsPerComponent: 8, bytesPerRow: canvas,
                space: FogTileRenderer.gray, bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: full)
            return true
        }
        return drawn ? bytes : nil
    }

    /// Shades the fog for every tile pixel. `mask` covers the canvas (tile plus margin);
    /// nil means fog everywhere.
    private func shade(_ tile: TilePath, mask: [UInt8]?, canvas: Int, margin: Int, sigma: Double) -> CGImage? {
        let size = FogTileRenderer.tilePixels
        let base = SIMD3(Float(fogColor.red), Float(fogColor.green), Float(fogColor.blue))
        // Lit cloud tops and shaded hollows, both derived from the look's fog colour.
        let lit = base + (SIMD3(repeating: 1) - base) * 0.35
        let hollow = base * 0.80
        let alpha = Float(fogColor.alpha)
        let wisp = Float(wispiness)
        let shadowStrength = Float(shadowOpacity)
        // Light from the north-west: the shadow falls south-east of the fog, within the margin.
        let shadowOffset = min(Int((sigma * 0.8).rounded()), margin)
        let originX = tile.x * size, originY = tile.y * size

        // The loop runs for every pixel, so it works on raw buffers and precomputed wrap indices.
        let clouds = CloudNoise.clouds, detail = CloudNoise.detail
        func wrapped(_ origin: Int, _ period: Int) -> [Int] {
            (0..<size).map { ((origin + $0) % period + period) % period }
        }
        let cloudX = wrapped(originX, clouds.period), cloudY = wrapped(originY, clouds.period)
        let detailX = wrapped(originX, detail.period), detailY = wrapped(originY, detail.period)
        let maskBytes = mask ?? []
        let hasMask = mask != nil

        var out = [UInt8](repeating: 0, count: size * size * 4)
        out.withUnsafeMutableBufferPointer { out in
        clouds.values.withUnsafeBufferPointer { cloudValues in
        detail.values.withUnsafeBufferPointer { detailValues in
        maskBytes.withUnsafeBufferPointer { mask in
            for py in 0..<size {
                let cloudRow = cloudY[py] * clouds.period, detailRow = detailY[py] * detail.period
                let maskRow = (py + margin) * canvas + margin
                let shadowRow = (py + margin - shadowOffset) * canvas + margin - shadowOffset
                for px in 0..<size {
                    var fog: Float = 1, shadowFog: Float = 0
                    if hasMask {
                        fog = 1 - Float(mask[maskRow + px]) / 255
                        shadowFog = 1 - Float(mask[shadowRow + px]) / 255
                    }
                    let n = cloudValues[cloudRow + cloudX[px]] * 0.7 + detailValues[detailRow + detailX[px]] * 0.3
                    // Edges (and haze, which is all edge) break up along the cloud texture.
                    let edge = 4 * fog * (1 - fog)
                    let density = FogTileRenderer.smoothstep(0.05, 0.95, fog + (n - 0.5) * wisp * (0.35 + edge))
                    let fogAlpha = density * alpha * (0.94 + 0.06 * n)
                    var color = hollow + (lit - hollow) * FogTileRenderer.smoothstep(0.2, 0.85, n)
                    color += (lit - color) * (0.45 * edge)
                    // Shadow only falls on ground that is itself clear.
                    let shadowAlpha = shadowStrength * shadowFog * (1 - fog)
                    let outAlpha = fogAlpha + shadowAlpha * (1 - fogAlpha)
                    let premultiplied = color * fogAlpha
                    let i = (py * size + px) * 4
                    out[i] = UInt8(min(premultiplied.x, 1) * 255)
                    out[i + 1] = UInt8(min(premultiplied.y, 1) * 255)
                    out[i + 2] = UInt8(min(premultiplied.z, 1) * 255)
                    out[i + 3] = UInt8(min(outAlpha, 1) * 255)
                }
            }
        }
        }
        }
        }
        return out.withUnsafeMutableBytes { raw in
            CGContext(
                data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: FogTileRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        }
    }

    private static func smoothstep(_ low: Float, _ high: Float, _ x: Float) -> Float {
        let t = min(max((x - low) / (high - low), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: Shared resources

    /// No color management: the mask's gray levels are clarity values, not colors, and must
    /// reach the blend unchanged (a managed pipeline would gamma-convert 50% haze to ~20%).
    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let gray = CGColorSpaceCreateDeviceGray()

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
