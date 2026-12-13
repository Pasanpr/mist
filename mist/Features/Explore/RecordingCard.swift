import SwiftUI

/// Shows a recording in progress (time, distance, Stop), then a short summary once it's stopped.
struct RecordingCard: View {
    @Environment(Tracker.self) private var tracker
    @AppStorage(UnitSystem.storageKey) private var units = UnitSystem.regionDefault
    /// The summary that was dismissed, so it doesn't come back.
    @State private var dismissedSummary: Date?

    var body: some View {
        if let recording = tracker.recording {
            HStack(spacing: 12) {
                Circle().fill(.red).frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recording").font(.headline)
                    TimelineView(.periodic(from: recording.start, by: 1)) { context in
                        Text("\(duration(from: recording.start, to: context.date)) · \(units.format(meters: recording.meters))")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Stop", role: .destructive) { tracker.stopRecording() }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
        } else if let last = tracker.lastRecording, let end = last.end, dismissedSummary != last.start {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("Recorded \(units.format(meters: last.meters)) in \(duration(from: last.start, to: end))")
                    .font(.subheadline)
                Spacer()
                Button {
                    dismissedSummary = last.start
                } label: {
                    Label("Dismiss", systemImage: "xmark").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
        }
    }

    private func duration(from start: Date, to end: Date) -> String {
        Duration.seconds(max(0, end.timeIntervalSince(start).rounded()))
            .formatted(.time(pattern: end.timeIntervalSince(start) >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }
}
