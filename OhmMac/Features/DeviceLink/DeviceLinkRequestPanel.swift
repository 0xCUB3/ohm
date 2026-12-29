import AppKit
import OhmCore
import OhmDeviceLinkHost
import SwiftUI

/// Asks about a device that wants to link, over whatever app is in front and
/// without taking its keyboard. It goes once the device linked, or the request
/// was canceled or ran out.
@MainActor
final class DeviceLinkRequestPanel {
    // MARK: - Static Variables

    private static let gap: CGFloat = 12

    // MARK: - Variables

    private var shown: (id: UUID, panel: NSPanel)?

    // MARK: - Actions

    func show(_ request: DeviceLinkRequest, answer: @escaping (Bool) -> Void) {
        shown?.panel.close()
        let content = NSHostingView(rootView: DeviceLinkRequestView(request: request, answer: answer))
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.title = request.title
        panel.contentView = content
        let size = content.fittingSize
        let screen = NSScreen.main?.visibleFrame ?? .zero
        panel.setFrame(
            NSRect(
                x: screen.maxX - size.width - Self.gap, y: screen.maxY - size.height - Self.gap, width: size.width,
                height: size.height), display: true)
        panel.orderFrontRegardless()
        shown = (request.id, panel)
        let digits = request.number.filter(\.isNumber).map(String.init).joined(separator: " ")
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [
                .announcement: "\(request.title). \(digits)", .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    func close(_ id: UUID) {
        guard shown?.id == id else { return }
        shown?.panel.close()
        shown = nil
    }
}

extension DeviceLinkRequest {
    /// The device's name is its own word for itself, so it is never read as formatting.
    fileprivate var title: String { String(localized: "“\(deviceName)” wants to connect") }
}

private struct DeviceLinkRequestView: View {
    // MARK: - Variables

    let request: DeviceLinkRequest
    let answer: (Bool) -> Void
    @State private var hasConfirmed = false
    /// A panel that lands under a click already on its way doesn't take it.
    @State private var takesClicks = false

    private var device: String { request.deviceKind.isMac ? String(localized: "Mac") : request.deviceKind.rawValue }

    private var instruction: String {
        guard hasConfirmed else { return String(localized: "Check that your \(device) shows the same number.") }
        return request.deviceKind.isMac
            ? String(localized: "Now click Connect on your \(device).")
            : String(localized: "Now tap Connect on your \(device).")
    }

    /// A device its owner once limited stays so when it connects again.
    private var access: String {
        request.scope >= .approve
            ? BrowserDeviceLinkAccess.linkingGrants
            : String(localized: "It can see and send tabs and read Agents here, and they sync.")
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(verbatim: request.title).lineLimit(2)
            } icon: {
                Image(systemName: request.deviceKind.symbolName)
            }
            .font(.headline)
            Text(verbatim: request.number)
                .speechSpellsOutCharacters()
                .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("device-link-number")
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: instruction)
                Text(verbatim: access)
            }
            .font(.callout)
            HStack {
                Text(timerInterval: Date()...max(Date(), request.expiresAt), countsDown: true)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { answer(false) }
                Button("Connect") {
                    hasConfirmed = true
                    answer(true)
                }
                .disabled(hasConfirmed || !takesClicks)
            }
        }
        .padding(16)
        .frame(width: 320)
        .fixedSize()
        .orbitGlassSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .task {
            try? await Task.sleep(for: .seconds(1))
            takesClicks = true
        }
    }
}
