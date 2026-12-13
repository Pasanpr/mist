import Foundation

/// Tileable fractal value noise: the texture inside the fog. Built once, then sampled in world
/// pixel coordinates so clouds line up across map tiles.
nonisolated struct CloudNoise: Sendable {
    /// Repeats every `period` pixels in x and y.
    let period: Int
    /// Row-major, `period` × `period`.
    let values: [Float]

    /// - Parameters:
    ///   - spacing: Pixel size of the coarsest features; each further octave halves it.
    ///     `period` must be a multiple of it.
    init(period: Int, spacing: Int, octaves: Int, seed: UInt64) {
        precondition(period % spacing == 0 && spacing >> (octaves - 1) > 0)
        self.period = period
        var values = [Float](repeating: 0, count: period * period)
        var amplitude: Float = 1
        for octave in 0..<octaves {
            let step = spacing >> octave
            let lattice = period / step
            var random = SplitMix(seed: seed &+ UInt64(octave) &* 0x9E37_79B9)
            let grid = (0..<lattice * lattice).map { _ in random.nextUnit() }
            values.withUnsafeMutableBufferPointer { out in
                for y in 0..<period {
                    let gy = y / step, ty = CloudNoise.fade(Float(y % step) / Float(step))
                    let row0 = gy * lattice, row1 = ((gy + 1) % lattice) * lattice
                    for x in 0..<period {
                        let gx = x / step, tx = CloudNoise.fade(Float(x % step) / Float(step))
                        let gx1 = (gx + 1) % lattice
                        let top = grid[row0 + gx] + (grid[row0 + gx1] - grid[row0 + gx]) * tx
                        let bottom = grid[row1 + gx] + (grid[row1 + gx1] - grid[row1 + gx]) * tx
                        out[y * period + x] += (top + (bottom - top) * ty) * amplitude
                    }
                }
            }
            amplitude *= 0.5
        }
        // Stretch to the full 0…1 range.
        let low = values.min() ?? 0, high = values.max() ?? 1
        let scale = high > low ? 1 / (high - low) : 0
        self.values = values.map { ($0 - low) * scale }
    }

    /// Noise at a world pixel, 0…1. Wraps for any integer, negative included.
    func value(x: Int, y: Int) -> Float {
        let wx = ((x % period) + period) % period
        let wy = ((y % period) + period) % period
        return values[wy * period + wx]
    }

    /// Two layers with unrelated periods, so the pattern doesn't visibly repeat.
    static let clouds = CloudNoise(period: 1024, spacing: 256, octaves: 4, seed: 7)
    static let detail = CloudNoise(period: 640, spacing: 80, octaves: 3, seed: 19)

    /// Cloud texture at a world pixel, 0…1.
    static func cloud(x: Int, y: Int) -> Float {
        clouds.value(x: x, y: y) * 0.7 + detail.value(x: x, y: y) * 0.3
    }

    private static func fade(_ t: Float) -> Float {
        t * t * (3 - 2 * t)
    }
}

/// Small deterministic generator, so clouds look the same on every launch and device.
private nonisolated struct SplitMix {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func nextUnit() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24)
    }
}
