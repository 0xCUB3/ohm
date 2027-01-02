import OhmCore
import SwiftUI

/// ✦ opens Agents on a phone and toggles the Agents pane in a wide window.
struct VersoAgentsButton: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var paneIsOpen: Bool?
    let action: () -> Void

    private var label: Text {
        if paneIsOpen == true { return Text(AgentTerminology.shared.hide) }
        if paneIsOpen == nil, model.pageRunID != nil { return Text("Chat About This Page") }
        return Text(AgentTerminology.shared.title)
    }

    // MARK: - Body

    var body: some View {
        let state = model.offersAgents ? model.askStore?.shellStatusSummaries().first?.lifecycleState : nil
        let isFilled = paneIsOpen ?? (model.pageRunID != nil)
        Button(action: action) {
            VersoStar().fill(isFilled ? AnyShapeStyle(.foreground) : AnyShapeStyle(.clear))
                .stroke(.foreground, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                .frame(width: 19, height: 19)
                .foregroundStyle(state.flatMap(color(of:)).map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
        }
        .disabled(!model.offersAgents)
        .contextMenu {
            ForEach(model.pairedMacs.filter(\.isReachable)) { mac in
                OrbitViewScreenButton(macID: mac.id, macName: mac.name, namesMac: true).labelStyle(.titleAndIcon)
            }
        }
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: state?.title ?? ""))
    }

    /// Amber or red only when a run needs input or failed; working, waiting, and unread stay neutral.
    private func color(of state: BrowserAskLifecycleState) -> Color? {
        switch state.tone {
        case .warning: OhmStatusTone.warning.color
        case .danger: OhmStatusTone.danger.color
        default: nil
        }
    }
}

private struct VersoStar: Shape {
    func path(in rect: CGRect) -> Path {
        let (middle, bend) = (CGPoint(x: rect.midX, y: rect.midY), rect.width * 0.1)
        let tips = [(0.0, -1.0), (1.0, 0.0), (0.0, 1.0), (-1.0, 0.0)]
        return Path { path in
            path.move(to: CGPoint(x: middle.x, y: rect.minY))
            for (from, to) in zip(tips, tips.dropFirst() + tips.prefix(1)) {
                path.addQuadCurve(
                    to: CGPoint(x: middle.x + to.0 * rect.width / 2, y: middle.y + to.1 * rect.height / 2),
                    control: CGPoint(x: middle.x + (from.0 + to.0) * bend, y: middle.y + (from.1 + to.1) * bend))
            }
        }
    }
}
