import SwiftUI

extension View {
    /// Keeps full-width content on the leading side of a fold that runs down the middle of the
    /// screen (iPhone Duo, half open), so cards and pills never sit across the hinge.
    func avoidingFold() -> some View {
        modifier(AvoidingFold())
    }
}

private struct AvoidingFold: ViewModifier {
    /// Width to give up on the trailing side, measured from the fold.
    @State private var trailingInset: CGFloat = 0

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content
                .padding(.trailing, trailingInset)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    let width = proxy.size.width
                    let fold = proxy.reservedRegions(kind: .division)
                        .map(\.frame)
                        .first { $0.height > $0.width && $0.minX > 0 && $0.maxX < width }
                    return fold.map { width - $0.minX } ?? 0
                } action: { trailingInset = $0 }
        } else {
            content
        }
    }
}
