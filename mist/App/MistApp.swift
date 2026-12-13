import SwiftUI
import UIKit

@main struct MistApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appDelegate.tracker)
        }
    }
}

/// Owns the tracker so it exists even when the system relaunches the app in the background
/// (visit or significant-change monitoring) without creating any UI.
final class AppDelegate: NSObject, UIApplicationDelegate {
    let tracker = Tracker()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        tracker.resumeIfNeeded()
        return true
    }
}
