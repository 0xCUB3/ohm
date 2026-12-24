import AppKit
import OhmAgentRuntime
import SwiftUI

/// Says over every app which one an agent is using, with Stop. Escape stops it too, whichever app has the keyboard.
///
/// It comes with an agent's first action on an app and goes when the task ends, or a while after the last action.
/// Nothing of it exists in between.
@MainActor
final class OhmComputerUseBar {
    // MARK: - Static Variables

    static let shared = OhmComputerUseBar()

    /// How long an agent may think between two actions with the bar still up.
    private static let patience: Duration = .seconds(30)
    private static let topGap: CGFloat = 8
    private static let escape: UInt16 = 53

    // MARK: - Variables

    /// Who is using what now, the latest last.
    private var uses: [ComputerUse] = []
    private var panel: NSPanel?
    private var content: NSHostingView<OhmComputerUseBarView>?
    private var monitors: [Any] = []
    private var leaving: Task<Void, Never>?

    // MARK: - Actions

    func show(_ use: ComputerUse) {
        uses.removeAll { $0.chatID == use.chatID }
        uses.append(use)
        update()
        leaving?.cancel()
        leaving = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.patience)) != nil else { return }
            self?.hide()
        }
    }

    /// The task of the chat `chatID` ended.
    func end(_ chatID: UUID) {
        guard uses.contains(where: { $0.chatID == chatID }) else { return }
        uses.removeAll { $0.chatID == chatID }
        uses.isEmpty ? hide() : update()
    }

    /// Stops every agent that is using an app.
    private func stop() {
        let stopped = uses
        hide()
        for use in stopped { Task { await use.stop() } }
    }

    private func hide() {
        leaving?.cancel()
        leaving = nil
        uses.removeAll()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        panel?.close()
        panel = nil
        content = nil
    }

    private func update() {
        guard let use = uses.last else { return }
        let view = OhmComputerUseBarView(agent: use.agent, app: use.app) { [weak self] in self?.stop() }
        if let content {
            content.rootView = view
        } else {
            open(view)
        }
        place()
    }

    // MARK: - Actions - Panel

    private func open(_ view: OhmComputerUseBarView) {
        let content = NSHostingView(rootView: view)
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = content
        self.content = content
        self.panel = panel
        // Keys an agent sends go to its app alone, so only the person's Escape arrives here.
        let isEscape = { (event: NSEvent) in event.keyCode == Self.escape && !event.isARepeat }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if isEscape(event) { self?.stop() }
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if isEscape(event) { self?.stop() }
                return event
            },
        ].compactMap { $0 }
    }

    /// Under the menu bar, in the middle of the screen the person works on.
    private func place() {
        guard let panel, let content, let screen = NSScreen.main?.visibleFrame else { return }
        let size = content.fittingSize
        panel.setFrame(
            NSRect(
                x: (screen.midX - size.width / 2).rounded(), y: screen.maxY - size.height - Self.topGap,
                width: size.width, height: size.height), display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

struct OhmComputerUseBarView: View {
    // MARK: - Variables

    let agent: String
    let app: ComputerApp
    let stop: () -> Void
    @State private var hasEntered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var icon: NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID).map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
            Text("\(agent) is using \(app.name)")
                .lineLimit(1)
            Button("Stop", action: stop)
                .controlSize(.small)
                .help("Stop (esc)")
                .accessibilityIdentifier("computer-use-stop")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .orbitGlassSurface(in: Capsule())
        .fixedSize()
        .scaleEffect(hasEntered || reduceMotion ? 1 : CGFloat(DesignMotion.entranceScale))
        .opacity(hasEntered ? 1 : 0)
        .onAppear { withAnimation(.snappy(duration: 0.2)) { hasEntered = true } }
        .accessibilityElement(children: .contain)
    }
}
