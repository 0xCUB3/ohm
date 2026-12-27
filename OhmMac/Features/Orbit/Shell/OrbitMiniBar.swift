import SwiftUI

/// Shared 40 pt slim header bar for Mini Window and in-window Peek. Filled in by W47C.
struct OrbitMiniBar: View {
    // MARK: - Static Variables

    static let height: CGFloat = 40

    // MARK: - Variables

    let domain: String

    // MARK: - Body

    var body: some View {
        HStack {
            Text(verbatim: domain)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
        }
        .frame(height: Self.height)
    }
}
