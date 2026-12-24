import SwiftUI

/// What stands where a visual will be while it is written: its name and a
/// faint sketch that breathes, never its code.
struct OrbitAskVisualBuildingView: View {
    // MARK: - Static Variables

    private static let bars: [Double] = [0.42, 0.66, 0.5, 0.82, 0.6, 0.94, 0.74]
    private static let lines: [Double] = [0.58, 0.92, 0.84, 0.7, 0.88, 0.5]

    // MARK: - Variables

    let block: OrbitAskVisualBlock

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                if let title = block.title {
                    Text(verbatim: title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
                OrbitActivityShimmer(reduceMotion: reduceMotion) {
                    Text("Building visual…").font(.system(size: 13))
                }
            }
            sketch
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .mask(LinearGradient(colors: [.black, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom))
                .accessibilityHidden(true)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    // MARK: - Actions - Subviews

    private var sketch: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                switch block.kind.sketch {
                case .bars: drawBars(in: &context, size: size, time: time)
                case .lines: drawLines(in: &context, size: size, time: time)
                }
            }
        }
    }

    /// How strongly mark `index` shows: a slow wave that passes over the sketch.
    private func strength(_ index: Int, _ time: Double) -> Double {
        0.055 + 0.045 * (1 + sin(time * 1.7 - Double(index) * 0.75)) / 2
    }

    private func drawBars(in context: inout GraphicsContext, size: CGSize, time: Double) {
        let step = size.width / CGFloat(Self.bars.count)
        for (index, share) in Self.bars.enumerated() {
            let breath = 1 + 0.05 * sin(time * 1.7 - Double(index) * 0.75)
            let tall = size.height * share * breath
            let bar = CGRect(
                x: CGFloat(index) * step + step * 0.14, y: size.height - tall, width: step * 0.72, height: tall)
            context.fill(
                Path(roundedRect: bar, cornerRadius: 6, style: .continuous),
                with: .color(.primary.opacity(strength(index, time))))
        }
    }

    private func drawLines(in context: inout GraphicsContext, size: CGSize, time: Double) {
        var top: CGFloat = 0
        var index = 0
        while top + 12 <= size.height {
            // A larger shape now and then keeps it from reading as text alone.
            let isBlock = index % 4 == 2 && top + 64 <= size.height
            let share = isBlock ? 1 : Self.lines[index % Self.lines.count]
            let line = CGRect(x: 0, y: top, width: size.width * share, height: isBlock ? 64 : 12)
            context.fill(
                Path(roundedRect: line, cornerRadius: isBlock ? 10 : 6, style: .continuous),
                with: .color(.primary.opacity(strength(index, time))))
            top = line.maxY + 12
            index += 1
        }
    }
}
