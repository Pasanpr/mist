import CoreLocation
import SwiftUI

/// A small pill saying what tracking is doing right now. Tapping it explains.
struct TrackingStatusView: View {
    @Environment(Tracker.self) private var tracker
    @State private var explaining = false

    var body: some View {
        let status = Status(tracker: tracker)
        Button {
            explaining = true
        } label: {
            Label(status.title, systemImage: status.symbol)
                .font(.caption.weight(.medium))
                .foregroundStyle(status.tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tracking: \(status.title)")
        .accessibilityHint("Shows what this means")
        .popover(isPresented: $explaining) {
            Text(status.detail)
                .font(.subheadline)
                .padding()
                .frame(idealWidth: 280)
                .fixedSize(horizontal: false, vertical: true)
                .presentationCompactAdaptation(.popover)
        }
    }

    private struct Status {
        var title: String
        var symbol: String
        var tint: Color = .primary
        var detail: String

        init(tracker: Tracker) {
            switch tracker.authorization {
            case .denied, .restricted:
                self.init(title: "Location off", symbol: "location.slash", tint: .orange,
                          detail: "Mist can't see where you are, so nothing clears. Turn on location in Settings.")
                return
            case .notDetermined:
                self.init(title: "Waiting for location", symbol: "location",
                          detail: "Mist starts clearing fog once you allow location.")
                return
            default:
                break
            }
            switch tracker.activity {
            case .paused:
                let until = tracker.pausedUntil?.formatted(date: .omitted, time: .shortened) ?? ""
                self.init(title: "Paused until \(until)", symbol: "pause.circle",
                          detail: "Nothing is recorded until then. Resume any time in Settings.")
            case .recording:
                self.init(title: "Recording", symbol: "record.circle", tint: .red,
                          detail: "GPS stays on, even through short stops, until you tap Stop.")
            case .resting:
                self.init(title: "Resting", symbol: "moon.zzz",
                          detail: "You've stopped, so GPS is off to save battery. Mist starts again on its own when you leave this spot.")
            case .moving:
                let symbol = switch tracker.currentTier {
                case .foot?: "figure.walk"
                case .cycle?: "bicycle"
                case .transit?: "car"
                default: "location"
                }
                if tracker.canTrackInBackground {
                    self.init(title: "Exploring", symbol: symbol,
                              detail: "GPS is on and clearing fog as you move. It turns off by itself once you stop for a few minutes.")
                } else {
                    self.init(title: "Only while open", symbol: symbol, tint: .orange,
                              detail: "Mist clears fog only while it's open. Choose Always in Settings so it keeps exploring in the background.")
                }
            }
        }

        init(title: String, symbol: String, tint: Color = .primary, detail: String) {
            self.title = title
            self.symbol = symbol
            self.tint = tint
            self.detail = detail
        }
    }
}
