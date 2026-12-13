import CoreLocation
import SwiftUI

struct SettingsView: View {
    @Environment(Tracker.self) private var tracker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(UnitSystem.storageKey) private var units = UnitSystem.regionDefault
    @AppStorage(MapProvider.storageKey) private var mapProvider = MapProvider.mapbox
    @AppStorage(MapLook.storageKey) private var mapLook = MapLook.dusk
    @State private var choosingHome = false
    @State private var confirmingErase = false

    private var home: HomeStore { tracker.home }

    var body: some View {
        NavigationStack {
            Form {
                locationSection
                homeSection
                Section("Map") {
                    if mapProvider == .mapbox {
                        Picker("Style", selection: $mapLook) {
                            ForEach(MapLook.allCases) { Text($0.name).tag($0) }
                        }
                    }
                    Picker("Map", selection: $mapProvider) {
                        ForEach(MapProvider.allCases) { Text($0.name).tag($0) }
                    }
                }
                Section("Units") {
                    Picker("Distances", selection: $units) {
                        ForEach(UnitSystem.allCases) { Text($0.name).tag($0) }
                    }
                }
                Section {
                    Button("Erase all data", role: .destructive) { confirmingErase = true }
                } header: {
                    Text("Data")
                } footer: {
                    Text("Everything Mist knows stays on this iPhone: the places you've uncovered, your home and recent stays.")
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.versionDescription)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $choosingHome) {
                HomePickerView(initial: home.home?.coordinate ?? tracker.lastSample?.coordinate) { point in
                    home.setHome(point)
                }
            }
            .confirmationDialog("Erase all data?", isPresented: $confirmingErase, titleVisibility: .visible) {
                Button("Erase everything", role: .destructive) { Task { await tracker.eraseAll() } }
            } message: {
                Text("The whole map goes back to fog, and your home is forgotten. This can't be undone.")
            }
        }
    }

    // MARK: Sections

    private var locationSection: some View {
        Section {
            LabeledContent("Location access") {
                Text(accessDescription).foregroundStyle(tracker.canTrackInBackground ? Color.secondary : Color.orange)
            }
            if !tracker.canTrackInBackground {
                Button("Open iPhone Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if tracker.isPaused, let until = tracker.pausedUntil {
                LabeledContent("Paused until", value: until.formatted(date: .omitted, time: .shortened))
                Button("Resume now") { tracker.resume() }
            } else {
                Menu("Pause tracking") {
                    Button("For 1 hour") { tracker.pause(until: Date().addingTimeInterval(3_600)) }
                    Button("For 4 hours") { tracker.pause(until: Date().addingTimeInterval(4 * 3_600)) }
                    Button("Until tomorrow morning") { tracker.pause(until: Self.tomorrowMorning) }
                }
            }
        } header: {
            Text("Tracking")
        } footer: {
            Text("Mist quietly clears fog wherever you go and rests while you're still. Pausing stops it recording, then it picks up again on its own.")
        }
    }

    private var homeSection: some View {
        Section {
            if let current = home.home {
                LabeledContent("Home") { PlaceName(coordinate: current.coordinate) }
                Button("Change home") { choosingHome = true }
                if let here = tracker.lastSample?.coordinate {
                    Button("Set to where I am now") { home.setHome(here) }
                }
                Button("Remove home", role: .destructive) { home.clearHome() }
            } else {
                LabeledContent("Home", value: "Not set")
                if let suggestion = home.suggestion {
                    Button {
                        home.acceptSuggestion()
                    } label: {
                        HStack(spacing: 4) {
                            Text("Use")
                            PlaceName(coordinate: suggestion.coordinate, fallback: "the suggested place")
                        }
                    }
                }
                if let here = tracker.lastSample?.coordinate {
                    Button("Set to where I am now") { home.setHome(here) }
                }
                Button("Choose on map") { choosingHome = true }
            }
        } header: {
            Text("Home")
        } footer: {
            Text("Fog drifts back sooner around home, so your own neighbourhood is worth revisiting. Places far away stay clear much longer. If you don't set a home, Mist will suggest one after a few nights.")
        }
    }

    // MARK: Helpers

    private var accessDescription: String {
        switch tracker.authorization {
        case .authorizedAlways: tracker.hasFullAccuracy ? "Always" : "Always, but not precise"
        case .authorizedWhenInUse: "Only while open"
        case .denied, .restricted: "Off"
        case .notDetermined: "Not asked yet"
        @unknown default: "Unknown"
        }
    }

    /// 7 am tomorrow.
    private static var tomorrowMorning: Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        return calendar.date(bySettingHour: 7, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }
}

private extension Bundle {
    var versionDescription: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
