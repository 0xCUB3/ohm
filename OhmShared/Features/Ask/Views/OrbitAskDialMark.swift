import OhmCore
import SwiftUI

/// How far agents go where a message is sent, in words once they ask nothing first.
struct OrbitAskDialMark: View {
    // MARK: - Variables

    let dial: TrustDialMode

    // MARK: - Body

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: dial.symbolName).imageScale(.small)
            if dial == .handsFree { Text(verbatim: dial.title) }
        }
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: dial.title))
    }
}
