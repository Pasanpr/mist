import SwiftUI

/// Asks the user to confirm a detected home, or whether they've moved.
struct HomeSuggestionCard: View {
    let home: HomeStore

    var body: some View {
        if let suggestion = home.suggestion {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    switch suggestion {
                    case .confirm:
                        Text("Is this home?").font(.headline)
                    case .moved:
                        Text("Have you moved?").font(.headline)
                    }
                } icon: {
                    Image(systemName: "house")
                }
                HStack(spacing: 4) {
                    Text(suggestion.isMove ? "You've been sleeping near" : "You've spent most nights near")
                    PlaceName(coordinate: suggestion.coordinate, fallback: "one place")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                Text(suggestion.isMove
                     ? "If you've moved, your old neighbourhood stays uncovered as a memory."
                     : "Fog drifts back sooner around home, so it's worth exploring again and again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack {
                    Button(suggestion.isMove ? "Yes, I moved" : "Yes, that's home") { home.acceptSuggestion() }
                        .buttonStyle(.borderedProminent)
                    Button("No") { home.declineSuggestion() }
                        .buttonStyle(.bordered)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
        }
    }
}

private extension HomeSuggestion {
    var isMove: Bool {
        if case .moved = self { return true }
        return false
    }
}
