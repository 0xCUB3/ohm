import SwiftUI

/// The floating player's controls, laid out as the system's own player lays
/// them out: closing and returning at the top, playback in the middle and the
/// timeline along the bottom, each on its own glass.
enum BrowserPictureInPictureControls {
    // MARK: - Types

    /// What the controls ask of the player.
    struct Actions {
        let playPause: () -> Void
        let skip: (TimeInterval) -> Void
        let seek: (TimeInterval) -> Void
        let restore: () -> Void
        let close: () -> Void
    }

    /// Close and Return to Tab, in one capsule at the top's middle.
    struct Top: View {
        let actions: Actions

        var body: some View {
            HStack(spacing: 4) {
                control("Close", symbol: "xmark", action: actions.close)
                control("Return to Tab", symbol: "pip.exit", action: actions.restore)
            }
            .padding(4)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .fixedSize()
        }
    }

    /// Skip back, play or pause, and skip forward.
    struct Transport: View {
        // MARK: - Static Variables

        private static let playDiameter: CGFloat = 40

        // MARK: - Variables

        let playback: BrowserPictureInPicturePlayback
        let actions: Actions

        var body: some View {
            let playTitle: LocalizedStringResource = playback.isPlaying ? "Pause" : "Play"
            HStack(spacing: 8) {
                if playback.offersSeeking {
                    control(
                        "Skip Back 10 Seconds", symbol: "gobackward.10",
                        action: { actions.skip(-BrowserPictureInPicturePlayback.skipInterval) })
                }
                control(
                    playTitle,
                    symbol: playback.isPlaying ? "pause.fill" : "play.fill",
                    diameter: Self.playDiameter, symbolSize: 22, action: actions.playPause
                )
                if playback.offersSeeking {
                    control(
                        "Skip Forward 10 Seconds", symbol: "goforward.10",
                        action: { actions.skip(BrowserPictureInPicturePlayback.skipInterval) })
                }
            }
            .padding(4)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .fixedSize()
        }
    }

    /// Where the video stands, how long it runs and what remains, with a bar
    /// that moves within it; a live video shows that it is live instead.
    struct Timeline: View {
        // MARK: - Static Variables

        static let height: CGFloat = 28

        // MARK: - Variables

        let playback: BrowserPictureInPicturePlayback
        let actions: Actions

        @State private var scrubbed: TimeInterval?

        /// Whether the timeline has anything to show: a live video, or one it
        /// can move within.
        static func shows(_ playback: BrowserPictureInPicturePlayback) -> Bool {
            playback.isLive || playback.offersSeeking
        }

        var body: some View {
            Group {
                if playback.isLive {
                    content(elapsed: 0)
                } else if !playback.isPlaying {
                    content(elapsed: scrubbed ?? playback.elapsed(at: Date()))
                } else {
                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                        content(elapsed: scrubbed ?? playback.elapsed(at: context.date))
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: Self.height)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
        }

        @ViewBuilder
        private func content(elapsed: TimeInterval) -> some View {
            if playback.isLive {
                HStack(spacing: 0) {
                    Label("Live", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.semibold))
                    Spacer(minLength: 0)
                }
            } else if let duration = playback.duration, playback.offersSeeking {
                HStack(spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            time(elapsed, of: duration)
                            scrubber(elapsed: elapsed, duration: duration)
                            time(-(duration - elapsed), of: duration)
                        }
                        scrubber(elapsed: elapsed, duration: duration)
                    }
                }
            }
        }

        private static func spoken(_ seconds: TimeInterval, of duration: TimeInterval) -> String {
            let pattern: Duration.TimeFormatStyle.Pattern = duration >= 3600 ? .hourMinuteSecond : .minuteSecond
            return Duration.seconds(abs(seconds).rounded(.down)).formatted(.time(pattern: pattern))
        }

        private func time(_ seconds: TimeInterval, of duration: TimeInterval) -> some View {
            let text = Self.spoken(seconds, of: duration)
            return Text(verbatim: seconds < 0 ? "-\(text)" : text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityHidden(true)
        }

        private func scrubber(elapsed: TimeInterval, duration: TimeInterval) -> some View {
            BrowserPictureInPictureScrubber(
                fraction: duration > 0 ? elapsed / duration : 0,
                onScrub: { scrubbed = $0 * duration },
                onRelease: { fraction in
                    scrubbed = nil
                    actions.seek(fraction * duration)
                },
                onEnd: { scrubbed = nil }
            )
            .frame(minWidth: 72)
            .accessibilityElement()
            .accessibilityLabel(Text("Playback Position"))
            .accessibilityValue(Text("\(Self.spoken(elapsed, of: duration)) of \(Self.spoken(duration, of: duration))"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: actions.skip(BrowserPictureInPicturePlayback.skipInterval)
                case .decrement: actions.skip(-BrowserPictureInPicturePlayback.skipInterval)
                @unknown default: break
                }
            }
            .help(String(localized: "Playback Position"))
        }
    }

    // MARK: - Actions - Drawing

    private static func control(
        _ title: LocalizedStringResource,
        symbol: String,
        diameter: CGFloat = 28,
        symbolSize: CGFloat = 13,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .accessibilityLabel(Text(title))
        }
        .buttonStyle(
            BrowserFieldButtonStyle(
                symbolSize: symbolSize,
                size: CGSize(width: diameter, height: diameter))
        )
        .help(String(localized: title))
    }
}

/// The timeline's bar: how far the video has played along a thin track, with
/// a handle that a press or drag moves anywhere along it. It follows playback
/// until a drag takes it, and the video moves when the drag lets go; a drag
/// that is cancelled, or a bar that goes, moves nothing.
private struct BrowserPictureInPictureScrubber: View {
    // MARK: - Variables

    let fraction: Double
    let onScrub: (Double) -> Void
    let onRelease: (Double) -> Void
    /// The drag is over, released or cancelled, or the bar went.
    let onEnd: () -> Void

    @State private var isHovered = false
    @GestureState private var isDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Actions - Drawing

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let shown = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: Self.track)
                Capsule().fill(.white).frame(width: shown * width, height: Self.track)
                Circle()
                    .fill(.white)
                    .frame(width: Self.handle, height: Self.handle)
                    .scaleEffect(isDragging ? 1.25 : isHovered ? 1.1 : 1)
                    .position(x: shown * width, y: geometry.size.height / 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, dragging, _ in dragging = true }
                    .onChanged { drag in onScrub(min(max(drag.location.x / width, 0), 1)) }
                    .onEnded { drag in onRelease(min(max(drag.location.x / width, 0), 1)) }
            )
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDragging)
        .onChange(of: isDragging) { _, dragging in
            if !dragging { onEnd() }
        }
        .onDisappear(perform: onEnd)
    }

    private static let track: CGFloat = 4
    private static let handle: CGFloat = 10
}
