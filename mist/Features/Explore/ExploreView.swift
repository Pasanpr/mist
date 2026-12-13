import CoreLocation
import CoreMotion
import SwiftUI

/// The main screen for now: the fogged map, a recenter button, a banner if location permission
/// needs fixing, and a collapsible debug panel for tracking status and previewing decay.
struct ExploreView: View {
    @Environment(Tracker.self) private var tracker
    /// Days added to "today" to preview how the fog returns (debug).
    @State private var timeTravelDays = 0.0
    /// Which map SDK draws the base map (trial, debug).
    @AppStorage("mapProvider") private var mapProvider = MapProvider.mapbox
    /// Trial look for the Mapbox map (debug).
    @AppStorage("mapLook") private var mapLook = MapLook.dusk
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
                            FogMapView(store: store, clarity: clarity, storeVersion: tracker.storeVersion, follow: follow)
                        case .mapbox:
                            MapboxFogMapView(store: store, clarity: clarity, storeVersion: tracker.storeVersion,
                                             look: mapLook, follow: follow)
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
                    DebugPanel(timeTravelDays: $timeTravelDays, mapProvider: $mapProvider, mapLook: $mapLook)
                }
            }
        }
    }

    private var clarity: FogClarity {
        // Whole days, so the fog only re-renders when the day changes.
        let today = FogCalendar.dayValue(for: Date()).rounded(.down) + timeTravelDays
        return FogClarity(model: DecayModel(config: tracker.config), today: today,
                          home: tracker.home.home?.coordinate)
    }
}

private struct DebugPanel: View {
    @Environment(Tracker.self) private var tracker
    @Binding var timeTravelDays: Double
    @Binding var mapProvider: MapProvider
    @Binding var mapLook: MapLook
    @State private var expanded = false
    @State private var confirmingErase = false
    @AppStorage(UnitSystem.storageKey) private var units = UnitSystem.regionDefault

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    Label("Debug", systemImage: expanded ? "chevron.down" : "chevron.up")
                        .font(.headline)
                }
                .buttonStyle(.plain)
                Spacer()
            }

            if timeTravelDays > 0 || expanded {
                VStack(alignment: .leading, spacing: 2) {
                    Text(timeTravelDays == 0 ? "Time travel: today" : "Time travel: \(Int(timeTravelDays)) days from now")
                        .font(.caption.monospacedDigit())
                    Slider(value: $timeTravelDays, in: 0...1_500, step: 15)
                }
            }

            if mapProvider == .mapbox {
                // Always visible while trialling looks, so they're quick to flip through on a walk.
                Picker("Look", selection: $mapLook) {
                    ForEach(MapLook.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            if expanded {
                Picker("Map", selection: $mapProvider) {
                    Text("Mapbox").tag(MapProvider.mapbox)
                    Text("Apple").tag(MapProvider.apple)
                }
                .pickerStyle(.segmented)

                Group {
                    Text("Location: \(tracker.authorization.label)\(tracker.hasFullAccuracy ? "" : " (approximate only!)")")
                    Text("Motion: \(tracker.motionAuthorization.label)")
                    Text("Tracking: \(String(describing: tracker.activity))")
                    Text("Mode: \(tracker.currentTier.map { "\($0)" } ?? "–")\(tracker.isStationary ? ", stationary" : "")")
                    if let sample = tracker.lastSample {
                        Text("Last fix: ±\(Int(sample.horizontalAccuracy)) m, \(speedText(sample.speed)), \(sample.timestamp.formatted(date: .omitted, time: .standard))\(sample.isSimulated ? ", simulated" : "")")
                    }
                    Text("Samples: \(tracker.acceptedSamples) used, \(tracker.rejectedSamples) dropped")
                    Text("Cells touched this session: \(tracker.cellsTouchedThisSession)")
                }
                .font(.caption.monospacedDigit())

                HStack {
                    Spacer()
                    Button("Rest now") { tracker.rest() }
                        .disabled(tracker.activity != .moving)
                    Button("Erase all", role: .destructive) { confirmingErase = true }
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }

            if let error = tracker.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
        .confirmationDialog("Erase every revealed cell?", isPresented: $confirmingErase, titleVisibility: .visible) {
            Button("Erase all", role: .destructive) { Task { await tracker.eraseAll() } }
        }
    }

    private func speedText(_ speed: Double) -> String {
        speed < 0 ? "speed ?" : units.format(metersPerSecond: speed)
    }
}

/// Shown only when location permission stops Mist from tracking everywhere. The system prompts
/// can't be shown again once answered, so this sends the user to Settings.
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

enum MapProvider: String {
    case apple, mapbox
}
