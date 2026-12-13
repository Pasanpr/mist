import Foundation
import MapKit

/// Feeds `FogTileRenderer` tiles to MapKit for one fixed set of clarity inputs.
///
/// Immutable on purpose: `MKTileOverlayRenderer.reloadData()` drops its tiles but never asks a
/// custom `loadTile` for new ones, so `FogMapView` swaps in a new overlay when the fog changes.
/// MapKit calls `loadTile` on background threads.
nonisolated final class FogTileOverlay: MKTileOverlay, @unchecked Sendable {
    private let store: FogStore
    private let clarity: FogClarity
    private let renderer: FogTileRenderer
    private let cache = NSCache<NSString, NSData>()

    init(store: FogStore, clarity: FogClarity, renderer: FogTileRenderer = FogTileRenderer()) {
        self.store = store
        self.clarity = clarity
        self.renderer = renderer
        super.init(urlTemplate: nil)
        tileSize = CGSize(width: 256, height: 256)
        maximumZ = CellID.zoom
        canReplaceMapContent = false
        cache.countLimit = 512
    }

    override func loadTile(at path: MKTileOverlayPath) async throws -> Data {
        let tile = TilePath(x: path.x, y: path.y, z: path.z)
        let key = tile.description as NSString
        if let cached = cache.object(forKey: key) { return cached as Data }

        let range = renderer.chunkRange(for: tile)
        let chunks = await store.chunks(x: range.x, y: range.y)
        guard let data = renderer.renderPNG(tile, chunks: chunks, clarity: clarity) else {
            throw CocoaError(.coderInvalidValue)
        }
        cache.setObject(data as NSData, forKey: key)
        return data
    }
}
