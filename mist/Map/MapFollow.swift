import Observation
import SwiftUI

/// Shared between the map views and the recenter button: whether the camera is following the
/// user, and requests to start following again.
@Observable
final class MapFollow {
    /// Set by the map: false once the user pans away.
    var isFollowing = true
    /// Bumped by `recenter()`; maps follow the user again when it changes.
    private(set) var recenterRequests = 0

    func recenter() {
        recenterRequests += 1
    }
}

/// Puts the map back on the user. Filled while it's already following.
struct RecenterButton: View {
    let follow: MapFollow

    var body: some View {
        Button {
            follow.recenter()
        } label: {
            Image(systemName: follow.isFollowing ? "location.fill" : "location")
                .font(.title3.weight(.medium))
                .frame(width: 48, height: 48)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .background(.regularMaterial, in: Circle())
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .accessibilityLabel("Show my location")
    }
}
