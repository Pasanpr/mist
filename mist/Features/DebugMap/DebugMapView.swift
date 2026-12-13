import CoreLocation
import MapKit
import SwiftUI

/// M2 debug screen: the map with revealed cells drawn as squares, plus a tracking status panel.
///
/// Cells are colored by the tier keeping them clear and drawn more opaque the clearer they are.
/// Decay ignores home for now (home arrives in M4). The real fog rendering comes in M3.
struct DebugMapView: View {
    @Environment(Tracker.self) private var tracker
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var cells: [DebugCell] = []
    @State private var notice: String?

    /// Above this many chunks in view, cells aren't drawn (too many polygons for a debug view).
    private static let maxChunks = 64
    private static let maxCells = 4_000

    var body: some View {
        Map(position: $position) {
            UserAnnotation()
            ForEach(cells) { cell in
                MapPolygon(coordinates: cell.corners)
                    .foregroundStyle(cell.color.opacity(0.15 + 0.5 * cell.clarity))
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleRegion = context.region
            reloadCells()
        }
        .onChange(of: tracker.storeVersion) {
            reloadCells()
        }
        .safeAreaInset(edge: .bottom) {
            DebugPanel(notice: notice, visibleCells: cells.count)
        }
    }

    private func reloadCells() {
        guard let region = visibleRegion, let store = tracker.store else { return }
        guard let ids = ChunkID.covering(region, limit: DebugMapView.maxChunks) else {
            cells = []
            notice = "Zoom in to see cells"
            return
        }
        Task {
            let chunks = await store.chunks(ids)
            let model = DecayModel(config: tracker.config)
            let today = FogCalendar.dayValue(for: Date())
            var result: [DebugCell] = []
            for chunk in chunks {
                for (cell, state) in chunk.storedCells {
                    let evaluation = model.evaluate(state, distanceFromHome: nil, today: today)
                    result.append(DebugCell(cell: cell, tier: evaluation.governingTier, clarity: evaluation.clarity))
                    if result.count >= DebugMapView.maxCells { break }
                }
            }
            cells = result
            notice = result.count >= DebugMapView.maxCells ? "Showing the first \(DebugMapView.maxCells) cells" : nil
        }
    }
}

private struct DebugCell: Identifiable {
    let id: UInt64
    let corners: [CLLocationCoordinate2D]
    let tier: Tier?
    let clarity: Double

    init(cell: CellID, tier: Tier?, clarity: Double) {
        id = cell.key
        let x = Double(cell.x), y = Double(cell.y)
        corners = [SIMD2(x, y), SIMD2(x + 1, y), SIMD2(x + 1, y + 1), SIMD2(x, y + 1)]
            .map { Mercator.point(at: $0, zoom: CellID.zoom).clCoordinate }
        self.tier = tier
        self.clarity = clarity
    }

    var color: Color {
        switch tier {
        case .transit: .blue
        case .cycle: .orange
        case .foot: .green
        case .dwell: .purple
        case nil: .gray
        }
    }
}

private struct DebugPanel: View {
    @Environment(Tracker.self) private var tracker
    let notice: String?
    let visibleCells: Int
    @State private var confirmingErase = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tracker.isTracking ? "Tracking" : "Not tracking")
                    .font(.headline)
                Spacer()
                Button(tracker.isTracking ? "Stop" : "Start") {
                    tracker.isTracking ? tracker.stopTracking() : tracker.startTracking()
                }
                .buttonStyle(.borderedProminent)
            }

            Group {
                Text("Location: \(tracker.authorization.label)\(tracker.hasFullAccuracy ? "" : " (approximate only!)")")
                Text("Motion: \(tracker.motionAuthorization.label)")
                Text("Mode: \(tracker.currentTier.map { "\($0)" } ?? "–")\(tracker.isStationary ? ", stationary" : "")")
                if let sample = tracker.lastSample {
                    Text("Last fix: ±\(Int(sample.horizontalAccuracy)) m, \(speedText(sample.speed)), \(sample.timestamp.formatted(date: .omitted, time: .standard))\(sample.isSimulated ? ", simulated" : "")")
                }
                Text("Samples: \(tracker.acceptedSamples) used, \(tracker.rejectedSamples) dropped")
                Text("Cells: \(tracker.cellsTouchedThisSession) touched this session, \(visibleCells) in view")
                if let notice { Text(notice).foregroundStyle(.secondary) }
                if let error = tracker.lastError { Text(error).foregroundStyle(.red) }
            }
            .font(.caption.monospacedDigit())

            HStack {
                if tracker.authorization == .authorizedWhenInUse {
                    Button("Allow Always") { tracker.requestAlwaysAuthorization() }
                }
                Spacer()
                Button("Erase all", role: .destructive) { confirmingErase = true }
            }
            .font(.caption)
            .buttonStyle(.bordered)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
        .confirmationDialog("Erase every revealed cell?", isPresented: $confirmingErase, titleVisibility: .visible) {
            Button("Erase all", role: .destructive) { Task { await tracker.eraseAll() } }
        }
    }

    private func speedText(_ speed: Double) -> String {
        speed < 0 ? "speed ?" : "\(String(format: "%.1f", speed * 3.6)) km/h"
    }
}

private extension CLAuthorizationStatus {
    var label: String {
        switch self {
        case .notDetermined: "not asked"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorizedAlways: "always"
        case .authorizedWhenInUse: "while using"
        @unknown default: "unknown"
        }
    }
}

private extension CMAuthorizationStatus {
    var label: String {
        switch self {
        case .notDetermined: "not asked"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorized: "allowed"
        @unknown default: "unknown"
        }
    }
}

extension ChunkID {
    /// Chunks overlapping a map region, or `nil` if there are more than `limit`.
    /// Regions crossing the antimeridian aren't handled.
    static func covering(_ region: MKCoordinateRegion, limit: Int) -> [ChunkID]? {
        let center = region.center, span = region.span
        let northWest = GeoPoint(latitude: center.latitude + span.latitudeDelta / 2,
                                 longitude: center.longitude - span.longitudeDelta / 2)
        let southEast = GeoPoint(latitude: center.latitude - span.latitudeDelta / 2,
                                 longitude: center.longitude + span.longitudeDelta / 2)
        let lo = Mercator.tileCoordinate(northWest, zoom: ChunkID.zoom)
        let hi = Mercator.tileCoordinate(southEast, zoom: ChunkID.zoom)
        let maxIndex = Double((1 << ChunkID.zoom) - 1)
        func clamp(_ v: Double) -> UInt32 { UInt32(min(max(v.rounded(.down), 0), maxIndex)) }
        let x0 = clamp(lo.x), x1 = clamp(hi.x), y0 = clamp(lo.y), y1 = clamp(hi.y)
        guard x0 <= x1, y0 <= y1 else { return [] }
        guard (Int(x1 - x0) + 1) * (Int(y1 - y0) + 1) <= limit else { return nil }
        return (y0...y1).flatMap { y in (x0...x1).map { x in ChunkID(x: x, y: y) } }
    }
}
