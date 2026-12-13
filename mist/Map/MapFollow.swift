import Observation
import SwiftUI

/// Shared between the map views and the location toolbar button: whether the camera is following the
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
