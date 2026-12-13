import SwiftUI

struct ContentView: View {
    @Environment(Tracker.self) private var tracker
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        DebugMapView()
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { tracker.flush() }
            }
    }
}
