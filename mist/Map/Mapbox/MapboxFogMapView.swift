@_spi(Experimental) import MapboxMaps
import SwiftUI

/// The fogged map on Mapbox (trial). Uses the Standard style with one of the trial `MapLook`s,
/// and draws fog with a `CustomRasterSource` fed by the same `FogTileRenderer` as the Apple map.
struct MapboxFogMapView: UIViewRepresentable {
    let store: FogStore
    let clarity: FogClarity
    /// Changes whenever new cells are saved.
    let storeVersion: Int
    let look: MapLook
    let follow: MapFollow
    /// Whether the app is in the foreground: the blue dot's location updates only run then.
    let isActive: Bool

    func makeCoordinator() -> MapboxFogController {
        MapboxFogController(store: store, clarity: clarity, storeVersion: storeVersion, look: look, follow: follow)
    }

    func makeUIView(context: Context) -> MapView {
        let mapView = MapView(frame: .zero, mapInitOptions: MapInitOptions(mapStyle: look.style))
        mapView.location.dataModel = context.coordinator.locationFeed.dataModel
        context.coordinator.locationFeed.setActive(isActive)
        mapView.location.options.puckType = .puck2D()
        // North stays up and each look sets its own tilt, so stray two-finger movements during a
        // pinch don't twist or tilt the map.
        mapView.gestures.options.rotateEnabled = false
        mapView.gestures.options.pitchEnabled = false
        mapView.gestures.options.simultaneousRotateAndPinchZoomEnabled = false
        mapView.ornaments.options.scaleBar.visibility = .hidden
        mapView.ornaments.options.compass.visibility = .hidden
        context.coordinator.attach(to: mapView)
        return mapView
    }

    func updateUIView(_ mapView: MapView, context: Context) {
        context.coordinator.update(clarity: clarity, storeVersion: storeVersion, look: look)
        context.coordinator.recenterIfRequested(follow.recenterRequests)
        context.coordinator.locationFeed.setActive(isActive)
    }

    static func dismantleUIView(_ mapView: MapView, coordinator: MapboxFogController) {
        coordinator.locationFeed.setActive(false)
    }
}

/// Owns the fog source on a Mapbox map: answers tile requests and re-renders visible tiles when
/// the fog changes. Updated tiles replace the old ones in place, so there's no flash of bare map.
final class MapboxFogController: ViewportStatusObserver {
    private static let sourceID = "mist-fog"
    private static let layerID = "mist-fog-layer"
    private static let clipSourceID = "mist-fog-clip"
    private static let clipLayerID = "mist-fog-clip-layer"
    /// Chunks loaded around the camera centre for clipping 3D content (each about 1.5–2.5 km).
    private static let clipChunkRadius: UInt32 = 3
    /// Cells at least this clear show their 3D buildings and trees.
    nonisolated private static let clipClarity = 0.4

    private let store: FogStore
    private var renderer = FogTileRenderer()
    private var look: MapLook
    private var clarity: FogClarity
    private var storeVersion: Int
    /// Bumped on every change so stale renders are dropped.
    private var generation = 0
    /// Tiles Mapbox currently wants drawn.
    private var requiredTiles: Set<TilePath> = []
    private var renders: [TilePath: Task<Void, Never>] = [:]
    private var clipTask: Task<Void, Never>?
    private let follow: MapFollow
    let locationFeed = MapLocationFeed()
    private var handledRecenter = 0
    private weak var mapView: MapView?
    private var cancelables = Set<AnyCancelable>()

    init(store: FogStore, clarity: FogClarity, storeVersion: Int, look: MapLook, follow: MapFollow) {
        self.store = store
        self.follow = follow
        handledRecenter = follow.recenterRequests
        self.look = look
        renderer.fogColor = look.fogColor
        self.clarity = clarity
        self.storeVersion = storeVersion
    }

    func attach(to mapView: MapView) {
        self.mapView = mapView
        mapView.viewport.addStatusObserver(self)
        followUser()
        mapView.mapboxMap.onStyleLoaded.observe { [weak self] _ in
            self?.addFogLayer()
        }.store(in: &cancelables)
        mapView.mapboxMap.onMapIdle.observe { [weak self] _ in
            self?.refreshClip()
        }.store(in: &cancelables)
    }

    func update(clarity newClarity: FogClarity, storeVersion newVersion: Int, look newLook: MapLook) {
        if newLook != look {
            look = newLook
            renderer.fogColor = newLook.fogColor
            generation += 1
            // A full style reload: the fog source is re-added once it finishes (see addFogLayer).
            mapView?.mapboxMap.mapStyle = newLook.style
            followUser()
        }
        guard newClarity.today != clarity.today || newClarity.home != clarity.home || newVersion != storeVersion
        else { return }
        clarity = newClarity
        storeVersion = newVersion
        generation += 1
        for tile in requiredTiles { render(tile) }
        refreshClip()
    }

    // MARK: Following the user

    func recenterIfRequested(_ requests: Int) {
        guard requests != handledRecenter else { return }
        handledRecenter = requests
        followUser()
    }

    private func followUser() {
        guard let viewport = mapView?.viewport else { return }
        // North up: Mapbox otherwise turns the map to the phone's compass heading.
        viewport.transition(to: viewport.makeFollowPuckViewportState(
            options: .init(bearing: .constant(0), pitch: look.pitch)))
    }

    func viewportStatusDidChange(from fromStatus: ViewportStatus, to toStatus: ViewportStatus,
                                 reason: ViewportStatusChangeReason) {
        // Following, or on the way to following; idle once the user pans away.
        let following = toStatus != .idle
        if follow.isFollowing != following { follow.isFollowing = following }
    }

    // MARK: Source

    private func addFogLayer() {
        guard let map = mapView?.mapboxMap, !map.sourceExists(withId: MapboxFogController.sourceID) else { return }
        // A new source asks for its tiles afresh, so forget what the old one had.
        for task in renders.values { task.cancel() }
        renders.removeAll()
        requiredTiles.removeAll()
        let options = CustomRasterSourceOptions(
            clientCallback: .fromCustomRasterSourceTileStatusChangedCallback(MapboxFogController.statusCallback(for: self)),
            minZoom: 0,
            maxZoom: UInt8(CellID.zoom),
            tileSize: UInt16(FogTileRenderer.tilePixels)
        )
        var layer = RasterLayer(id: MapboxFogController.layerID, source: MapboxFogController.sourceID)
        // Topmost slot, so unexplored streets and buildings stay hidden.
        layer.slot = .top
        // Removes 3D buildings, trees and landmarks under the fog, which would otherwise stick up
        // through it on a tilted map. Starts by covering the whole world until the outline is traced.
        var clipSource = GeoJSONSource(id: MapboxFogController.clipSourceID)
        clipSource.data = .geometry(MapboxFogController.clipGeometry(FogOutline()))
        var clip = ClipLayer(id: MapboxFogController.clipLayerID, source: MapboxFogController.clipSourceID)
        clip.clipLayerTypes = .constant([.model])
        clip.slot = .top
        do {
            try map.addSource(CustomRasterSource(id: MapboxFogController.sourceID, options: options))
            try map.addLayer(layer)
            try map.addSource(clipSource)
            try map.addLayer(clip)
        } catch {
            print("Mist: couldn't add fog layer: \(error)")
        }
        refreshClip()
    }

    // MARK: 3D clipping

    /// Re-traces the cleared areas around the camera and updates the clip polygon.
    private func refreshClip() {
        guard look.shows3D, let map = mapView?.mapboxMap,
              map.sourceExists(withId: MapboxFogController.clipSourceID) else { return }
        let center = map.cameraState.center
        let chunk = CellID(GeoPoint(latitude: center.latitude, longitude: center.longitude)).chunk
        let radius = MapboxFogController.clipChunkRadius
        let xs = (chunk.x - min(chunk.x, radius))...(chunk.x + radius)
        let ys = (chunk.y - min(chunk.y, radius))...(chunk.y + radius)
        let store = store, clarity = clarity
        clipTask?.cancel()
        clipTask = Task { [weak self] in
            let chunks = await store.chunks(x: xs, y: ys)
            let geometry = await Task.detached(priority: .utility) {
                MapboxFogController.clipGeometry(MapboxFogController.outline(of: chunks, clarity: clarity))
            }.value
            guard let self, !Task.isCancelled, let map = self.mapView?.mapboxMap,
                  map.sourceExists(withId: MapboxFogController.clipSourceID) else { return }
            map.updateGeoJSONSource(withId: MapboxFogController.clipSourceID, geoJSON: .geometry(geometry))
        }
    }

    nonisolated private static func outline(of chunks: [FogChunk], clarity: FogClarity) -> FogOutline {
        var clear = Set<CellID>()
        for chunk in chunks {
            for (cell, state) in chunk.storedCells where clarity.clarity(of: state, at: cell) >= clipClarity {
                clear.insert(cell)
            }
        }
        return FogOutline(clear: clear)
    }

    /// The fogged area as GeoJSON: the world with cleared areas cut out, plus fogged pockets.
    nonisolated private static func clipGeometry(_ outline: FogOutline) -> Geometry {
        func ring(_ corners: [FogOutline.Corner], counterClockwise: Bool) -> [LocationCoordinate2D] {
            var coordinates = corners.map { corner in
                let point = Mercator.point(at: SIMD2(Double(corner.x), Double(corner.y)), zoom: CellID.zoom)
                return LocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
            }
            return closed(coordinates: &coordinates, counterClockwise: counterClockwise)
        }
        func closed(coordinates: inout [LocationCoordinate2D], counterClockwise: Bool) -> [LocationCoordinate2D] {
            // GeoJSON wants outer rings counterclockwise and holes clockwise (in lon/lat).
            var area = 0.0
            for i in coordinates.indices {
                let a = coordinates[i], b = coordinates[(i + 1) % coordinates.count]
                area += a.longitude * b.latitude - b.longitude * a.latitude
            }
            if (area > 0) != counterClockwise { coordinates.reverse() }
            if let first = coordinates.first { coordinates.append(first) }
            return coordinates
        }
        let lat = Mercator.maxLatitude
        var world = [LocationCoordinate2D(latitude: -lat, longitude: -180), LocationCoordinate2D(latitude: -lat, longitude: 180),
                     LocationCoordinate2D(latitude: lat, longitude: 180), LocationCoordinate2D(latitude: lat, longitude: -180)]
        var polygons = [[closed(coordinates: &world, counterClockwise: true)]
            + outline.worldHoles.map { ring($0, counterClockwise: false) }]
        for island in outline.islands {
            polygons.append([ring(island.ring, counterClockwise: true)]
                + island.holes.map { ring($0, counterClockwise: false) })
        }
        return .multiPolygon(MultiPolygon(polygons))
    }

    /// Mapbox may call this from its render thread, so it's built outside the main actor and only
    /// passes plain tile coordinates back to it.
    nonisolated private static func statusCallback(for controller: MapboxFogController) -> CustomRasterSourceTileStatusChangedCallback {
        nonisolated(unsafe) weak let weakController = controller
        return { tileID, status in
            let tile = TilePath(x: Int(tileID.x), y: Int(tileID.y), z: Int(tileID.z))
            let needed = status == .required
            let gone = status == .notNeeded
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if needed {
                        weakController?.tileRequired(tile)
                    } else if gone {
                        weakController?.tileNotNeeded(tile)
                    }
                }
            }
        }
    }

    private func tileRequired(_ tile: TilePath) {
        guard requiredTiles.insert(tile).inserted else { return }
        render(tile)
    }

    private func tileNotNeeded(_ tile: TilePath) {
        requiredTiles.remove(tile)
        renders.removeValue(forKey: tile)?.cancel()
    }

    // MARK: Rendering

    private func render(_ tile: TilePath) {
        renders[tile]?.cancel()
        let store = store, renderer = renderer, clarity = clarity, generation = generation
        renders[tile] = Task { [weak self] in
            let range = renderer.chunkRange(for: tile)
            let chunks = await store.chunks(x: range.x, y: range.y)
            let image = await Task.detached(priority: .userInitiated) {
                renderer.render(tile, chunks: chunks, clarity: clarity)
            }.value
            guard let self, !Task.isCancelled, generation == self.generation,
                  self.requiredTiles.contains(tile), let image else { return }
            self.deliver(image, for: tile)
        }
    }

    private func deliver(_ image: CGImage, for tile: TilePath) {
        guard let map = mapView?.mapboxMap else { return }
        let tileID = CanonicalTileID(z: UInt8(tile.z), x: UInt32(tile.x), y: UInt32(tile.y))
        let data = CustomRasterSourceTileData(tileId: tileID, image: UIImage(cgImage: image))
        do {
            try map.setCustomRasterSourceTileData(forSourceId: MapboxFogController.sourceID, tiles: [data])
        } catch {
            print("Mist: couldn't set fog tile \(tile): \(error)")
        }
        renders[tile] = nil
    }
}
