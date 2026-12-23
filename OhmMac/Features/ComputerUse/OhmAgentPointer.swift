import OhmAgentRuntime
import SwiftUI

/// Where an agent works in a page or a window, as a part of its size.
struct OhmAgentMark: Equatable {
    // MARK: - Variables

    let place: UnitPoint
    let gesture: ComputerGesture
    /// Tells two clicks in one place apart.
    let id = UUID()

    // MARK: - Initializers

    /// `frame` is the control's, within something of `size`. Text begins at the top of a tall one.
    init?(_ gesture: ComputerGesture, at frame: CGRect, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return nil }
        let isTall = gesture == .type && frame.height > 60
        let x = isTall ? min(frame.minX + 24, frame.midX) : frame.midX
        let y = isTall ? frame.minY + 24 : frame.midY
        guard (0...size.width).contains(x), (0...size.height).contains(y) else { return nil }
        self.place = UnitPoint(x: x / size.width, y: y / size.height)
        self.gesture = gesture
    }
}

/// The marks agents leave on pages, for the pages themselves and their cards.
@MainActor
@Observable
final class OhmPageMarks {
    // MARK: - Static Variables

    static let shared = OhmPageMarks()

    // MARK: - Variables

    /// The last of each tab, until the agent lets go of it.
    var marks: [UUID: OhmAgentMark] = [:]
}

/// The agent's own pointer. It glides from place to place, dips as it clicks and is a text pointer where it types. It
/// is only drawn: the person's pointer and keyboard stay theirs, and no picture an agent gets holds it.
struct OhmAgentPointerView: View {
    // MARK: - Static Variables

    /// How long it stays where it is after its last move, over what the person reads.
    static let patience: Duration = .seconds(2.5)
    /// How far it runs ahead of what the agent does.
    nonisolated static let lead: Duration = .milliseconds(120)

    // MARK: - Variables

    let mark: OhmAgentMark?
    var size: CGFloat = 20
    /// Whether it stays for as long as there is a mark, as on a card.
    var stays = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The mark it has left, having stayed there long enough.
    @State private var left: UUID?

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            if let mark, stays || left != mark.id {
                pointer(mark)
                    // The dip keeps its own time, apart from the glide.
                    .geometryGroup()
                    // Its tip is the place.
                    .frame(width: 0, height: 0, alignment: .topLeading)
                    .position(x: mark.place.x * proxy.size.width, y: mark.place.y * proxy.size.height)
                    .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.05), value: mark)
                    .transition(.opacity)
                    .task(id: mark.id) {
                        guard !stays, (try? await Task.sleep(for: Self.patience)) != nil else { return }
                        withAnimation(.easeOut(duration: 0.3)) { left = mark.id }
                    }
            }
        }
        .animation(.easeOut(duration: 0.2), value: mark == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func pointer(_ mark: OhmAgentMark) -> some View {
        ZStack(alignment: .topLeading) {
            if mark.gesture == .type {
                shape(TextPointer(), width: size * 0.45).offset(x: -size * 0.22, y: -size * 0.5).transition(.opacity)
            } else {
                shape(ArrowPointer(), width: size * 0.66).transition(.opacity)
            }
        }
        .fixedSize()
        .phaseAnimator([1, mark.gesture == .press && !reduceMotion ? 0.78 : 1, 1], trigger: mark.id) { view, scale in
            view.scaleEffect(scale, anchor: .topLeading)
        } animation: { scale in
            // The dip comes as the glide ends.
            scale == 1 ? .spring(duration: 0.25, bounce: 0.3) : .easeOut(duration: 0.09).delay(0.16)
        }
    }

    private func shape(_ shape: some Shape, width: CGFloat) -> some View {
        shape.fill(Color.accentColor)
            .background {
                shape.stroke(.white, style: StrokeStyle(lineWidth: size * 0.16, lineCap: .round, lineJoin: .round))
            }
            .frame(width: width, height: size)
            .shadow(color: .black.opacity(0.3), radius: size * 0.1, y: size * 0.06)
    }
}

/// The arrow macOS points with.
private struct ArrowPointer: Shape {
    func path(in rect: CGRect) -> Path {
        let points = [(0, 0), (0, 0.86), (0.33, 0.68), (0.54, 1), (0.76, 0.91), (0.56, 0.6), (1, 0.6)]
        return Path { path in
            path.addLines(
                points.map { CGPoint(x: rect.minX + $0.0 * rect.width, y: rect.minY + $0.1 * rect.height) })
            path.closeSubpath()
        }
    }
}

/// The bar macOS points with over text.
private struct TextPointer: Shape {
    func path(in rect: CGRect) -> Path {
        let bar = rect.width * 0.22
        return Path { path in
            path.addRoundedRect(
                in: CGRect(x: rect.midX - bar / 2, y: rect.minY, width: bar, height: rect.height),
                cornerSize: CGSize(width: bar / 2, height: bar / 2))
            for y in [rect.minY, rect.maxY - bar] {
                path.addRoundedRect(
                    in: CGRect(x: rect.minX, y: y, width: rect.width, height: bar),
                    cornerSize: CGSize(width: bar / 2, height: bar / 2))
            }
        }
    }
}
