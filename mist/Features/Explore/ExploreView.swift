import CoreLocation
import SwiftUI

/// The main screen: the fogged map, map controls in the toolbar, and cards for a recording,
/// location permission that needs fixing, and a suggested home.
struct ExploreView: View {
    @Environment(Tracker.self) private var tracker
    /// The map's own location dot runs only while the app is on screen.
    @Environment(\.scenePhase) private var scenePhase
    /// Chosen in Settings.
    @AppStorage(MapProvider.storageKey) private var mapProvider = MapProvider.mapbox
    @AppStorage(MapLook.storageKey) private var mapLook = MapLook.dusk
    @State private var follow = MapFollow()
    @State private var showingSettings = false

    var body: some View {
        NavigationStack {
            // Stable container, so the modifiers below aren't re-created when the branch changes.
            ZStack {
                if let store = tracker.store {
                    Group {
                        switch mapProvider {
                        case .apple:
                            FogMapView(store: store, clarity: clarity, storeVersion: tracker.storeVersion, follow: follow,
                                       isActive: scenePhase != .background)
                        case .mapbox:
                            MapboxFogMapView(store: store, clarity: clarity, storeVersion: tracker.storeVersion,
                                             look: mapLook, follow: follow, isActive: scenePhase != .background)
                        }
                    }
                    // The map is a backdrop and reaches every edge; controls stay in the safe area.
                    .ignoresSafeArea()
                } else {
                    ContentUnavailableView("Fog storage unavailable", systemImage: "exclamationmark.triangle",
                                           description: Text(tracker.lastError ?? ""))
                }
            }
            // Map controls live in the toolbar with its default placement. The system puts the bar
            // at the top on most iPhones and moves it to the side edge on iPhone Duo, like Maps.
            .toolbar {
                ToolbarItemGroup {
                    if tracker.recording == nil {
                        Button { tracker.startRecording() } label: {
                            Label("Record", systemImage: "record.circle")
                        }
                    } else {
                        Button { tracker.stopRecording() } label: {
                            Label("Stop recording", systemImage: "stop.circle.fill")
                        }
                        .tint(.red)
                    }
                    Button { follow.recenter() } label: {
                        Label("Show my location", systemImage: follow.isFollowing ? "location.fill" : "location")
                    }
                    Button { showingSettings = true } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    RecordingCard()
                    LocationPermissionBanner()
                    HomeSuggestionCard(home: tracker.home)
                    // Bottom centre: clear of the navigation bar's touch area and of the map's
                    // logo and attribution button in the corners.
                    if tracker.store != nil {
                        TrackingStatusView()
                    }
                }
                .avoidingFold()
            }
        }
    }

    private var clarity: FogClarity {
        // Whole days, so the fog only re-renders when the day changes.
        let today = FogCalendar.dayValue(for: Date()).rounded(.down)
        return FogClarity(model: DecayModel(config: tracker.config), today: today,
                          home: tracker.home.home?.coordinate)
    }
}

private struct LocationPermissionBanner: View {
    @Environment(Tracker.self) private var tracker
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let message {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "location.slash")
                VStack(alignment: .leading, spacing: 6) {
                    Text(message).font(.subheadline)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .font(.subheadline.weight(.semibold))
                }
                Spacer(minLength: 0)
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
        }
    }

    private var message: String? {
        switch tracker.authorization {
        case .denied, .restricted:
            "Location is off for Mist, so the fog can't clear. Turn it on and choose Always."
        case .authorizedWhenInUse:
            "Mist only clears fog while it's open. Choose Always so it can quietly keep exploring in the background."
        default:
            tracker.hasFullAccuracy || tracker.authorization == .notDetermined
                ? nil : "Precise Location is off, so fog clears in big blurry patches. Turn it on in Settings."
        }
    }
}

/// Which map SDK draws the base map.
enum MapProvider: String, CaseIterable, Identifiable {
    case mapbox, apple

    static let storageKey = "mapProvider"

    var id: Self { self }

    var name: String {
        switch self {
        case .mapbox: "Mapbox"
        case .apple: "Apple Maps"
        }
    }
}
