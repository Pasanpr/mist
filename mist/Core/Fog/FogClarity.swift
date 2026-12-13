import Foundation

/// Everything needed to turn stored cells into clarity at one moment: the decay model, "today",
/// and the current home. Renderers take one of these so they don't care where the values come from
/// (real time, the debug time-travel slider, a home picked in M4).
nonisolated struct FogClarity: Sendable {
    var model: DecayModel
    /// Continuous day number (`FogCalendar.dayValue(for:)`).
    var today: Double
    var home: GeoPoint?

    init(model: DecayModel = DecayModel(), today: Double, home: GeoPoint? = nil) {
        self.model = model
        self.today = today
        self.home = home
    }

    /// 1 = fully clear, 0 = fully fogged.
    func clarity(of state: CellState, at cell: CellID) -> Double {
        model.clarity(of: state, distanceFromHome: home.map { cell.center.distance(to: $0) }, today: today)
    }
}
