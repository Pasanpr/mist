import SwiftUI

struct ContentView: View {
    @Environment(Tracker.self) private var tracker
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ExploreView()
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    tracker.requestPermissionsIfNeeded()
                } else {
                    tracker.flush()
                }
            }
    }
}
