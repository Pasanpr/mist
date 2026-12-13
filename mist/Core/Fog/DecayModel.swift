import Foundation

/// Decides how clear a cell is right now (ARCHITECTURE.md §5).
///
/// For every tier the cell was visited at:
///
///     duration = base(tier) × distanceMultiplier(distance from home) × repeatBonus(visitCount)
///     expiry   = lastVisitDay(tier) + duration
///
/// The tier with the latest expiry governs. The cell stays fully clear for `holdFraction` of that
/// duration, then hazes over along a smoothstep until it's fully fogged at expiry.
nonisolated struct DecayModel: Sendable {
    var config: MistConfig

    init(config: MistConfig = .standard) {
        self.config = config
    }

    struct Evaluation: Equatable, Sendable {
        /// 1 = fully clear, 0 = fully fogged.
        var clarity: Double
        /// Day number when the cell is fully fogged; `.infinity` if it never decays, 0 if never visited.
        var expiryDay: Double
        /// The tier whose visit currently keeps the cell clear.
        var governingTier: Tier?

        static let unvisited = Evaluation(clarity: 0, expiryDay: 0, governingTier: nil)
    }

    /// - Parameters:
    ///   - distanceFromHome: meters from the cell to the current home, or `nil` if no home is set.
    ///   - today: continuous day number (`FogCalendar.dayValue(for:)`).
    func evaluate(_ state: CellState, distanceFromHome: Double?, today: Double) -> Evaluation {
        let multiplier = distanceMultiplier(distanceFromHome: distanceFromHome)
        let bonus = repeatBonus(visitCount: state.visitCount)

        var best: (tier: Tier, lastVisit: Double, duration: Double, expiry: Double)?
        for tier in Tier.allCases {
            let lastVisit = state.lastVisitDay(for: tier)
            guard lastVisit > 0 else { continue }
            let duration = config.baseDurationDays[tier] * multiplier * bonus
            let expiry = Double(lastVisit) + duration
            if best == nil || expiry >= best!.expiry {
                best = (tier, Double(lastVisit), duration, expiry)
            }
        }
        guard let best else { return .unvisited }
        guard best.duration.isFinite else {
            return Evaluation(clarity: 1, expiryDay: .infinity, governingTier: best.tier)
        }

        let progress = best.duration > 0 ? (today - best.lastVisit) / best.duration : 1
        return Evaluation(clarity: clarity(progress: progress), expiryDay: best.expiry, governingTier: best.tier)
    }

    func clarity(of state: CellState, distanceFromHome: Double?, today: Double) -> Double {
        evaluate(state, distanceFromHome: distanceFromHome, today: today).clarity
    }

    /// Clarity for a point in a cell's life: 0 = just visited, 1 = expiry.
    func clarity(progress: Double) -> Double {
        let hold = min(max(config.holdFraction, 0), 1)
        if progress <= hold { return 1 }
        if progress >= 1 { return 0 }
        return 1 - smoothstep(hold, 1, progress)
    }

    func distanceMultiplier(distanceFromHome: Double?) -> Double {
        guard let distance = distanceFromHome else { return 1 }
        if distance >= config.neverDecayBeyondMeters { return .infinity }
        let stops = config.distanceStops
        guard let first = stops.first, let last = stops.last else { return 1 }
        if distance <= first.meters { return first.multiplier }
        if distance >= last.meters { return last.multiplier }
        for (lower, upper) in zip(stops, stops.dropFirst()) where distance <= upper.meters {
            let span = upper.meters - lower.meters
            let t = span > 0 ? (distance - lower.meters) / span : 1
            return lower.multiplier + (upper.multiplier - lower.multiplier) * t
        }
        return last.multiplier
    }

    func repeatBonus(visitCount: UInt16) -> Double {
        let n = Double(max(visitCount, 1))
        return min(config.repeatBonusCap, 1 + config.repeatBonusSlope * log2(n))
    }

    private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
