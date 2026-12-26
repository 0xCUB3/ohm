import OhmAgentRuntime
import SwiftUI

/// Single-window dock hosting a booted simulator or emulator without opening a separate OS window.
/// Allocates zero surface handles, timers, or polling tasks when no device is open or hidden.
struct OrbitDeviceDockView: View {
    // MARK: - Static Variables

    static let leaseOwner = OhmDeviceController.dockViewerOwner
    private static let orientations: [OhmDeviceOrientation] = [
        .portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight,
    ]

    // MARK: - Variables

    let controller: OhmDeviceController
    @Binding var activeDevice: OhmDeviceInfo?
    var isVisible: Bool = true
    var pendingRequestedDeviceID: String?
    var openError: (deviceID: String, message: String)?
    var onRetryOpen: ((String) -> Void)?
    var onSendScreenshotToAsk: ((OhmDeviceScreenshotResult) async -> Bool)?
    var onAgentLeaseChange: ((Bool) -> Void)?
    var onCollapse: (() -> Void)?
    var onClose: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var devices: [OhmDeviceInfo] = []
    @State private var activeLeases: [String: [String]] = [:]
    @State private var isRefreshing = false
    @State private var isPickerHovered = false
    @State private var bootingName: String?
    @State private var isCapturing = false
    @State private var orientationIndex = 0
    @State private var appearance: OhmDeviceAppearance = .light
    @State private var appearanceByDevice: [String: OhmDeviceAppearance] = [:]
    @State private var orientationIndexByDevice: [String: Int] = [:]
    @State private var contentSizeByDevice: [String: CGSize] = [:]
    @State private var status: (id: Int, text: String)?
    @State private var nextStatusID = 0
    @State private var canShutDown = false
    @State private var hasAgentLease = false
    @State private var lastLeaseRefreshID: String?
    private var hasBootedDevice: Bool { activeDevice?.isBooted == true }

    /// Resolves a framebuffer aspect ratio from live content size, device metadata, or platform defaults.
    static func aspectRatio(for device: OhmDeviceInfo?, contentSize: CGSize? = nil) -> CGFloat {
        if let contentSize, contentSize.width > 0, contentSize.height > 0 {
            return contentSize.width / contentSize.height
        }
        if let size = device?.screenSize, size.width > 0, size.height > 0 {
            return size.width / size.height
        }
        guard let device else { return 9.0 / 19.5 }
        return switch device.platform {
        case .ios, .iosPhysical: device.name.localizedCaseInsensitiveContains("iPad") ? 3.0 / 4.0 : 9.0 / 19.5
        case .android: 9.0 / 19.5
        case .watchOS: 4.0 / 5.0
        case .tvOS: 16.0 / 9.0
        case .visionOS: 16.0 / 10.0
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay { Color(nsColor: .separatorColor).opacity(0.6) }
            surfaceArea
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: isVisible) { if isVisible { await refreshDevices(forceRefresh: false) } }
        .task(id: activeDevice?.id) {
            syncDeviceControls(for: activeDevice)
            guard let id = activeDevice?.id else {
                (canShutDown, hasAgentLease, lastLeaseRefreshID) = (false, false, nil)
                return
            }
            canShutDown = await controller.canShutDown(deviceID: id, owner: Self.leaseOwner)
            let agentHoldsLease = activeLeases[id]?.contains(where: { $0 != Self.leaseOwner }) == true
            hasAgentLease = agentHoldsLease
            onAgentLeaseChange?(agentHoldsLease)
            if lastLeaseRefreshID != id {
                lastLeaseRefreshID = id
                let report = await controller.listDevices(forceRefresh: true)
                guard !Task.isCancelled, activeDevice?.id == id else { return }
                await applyDiscoveryReport(report, allowAutoSelect: false)
            }
        }
        .task(id: status?.id) {
            guard let id = status?.id else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled, status?.id == id { withAnimation(OrbitTokens.hoverFade) { status = nil } }
        }
    }

    // MARK: - Actions - Chrome

    private var headerBar: some View {
        let isDark = appearance == .dark
        return HStack(spacing: 2) {
            devicePicker
            if hasBootedDevice, hasAgentLease {
                Text("Agent")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help(Text("An agent holds the primary lease on this device."))
            }
            Spacer(minLength: 4)
            dockButton("house", "Home", hasBootedDevice) { runAction(.button(.home)) }
            if activeDevice?.platform.isAndroid == true {
                dockButton("rotate.right", "Rotate", hasBootedDevice) {
                    let next = (orientationIndex + 1) % Self.orientations.count
                    orientationIndex = next
                    if let id = activeDevice?.id { orientationIndexByDevice[id] = next }
                    runAction(.rotate(Self.orientations[next]))
                }
            }
            dockButton(isDark ? "sun.max" : "moon", isDark ? "Light Appearance" : "Dark Appearance", hasBootedDevice) {
                let next: OhmDeviceAppearance = isDark ? .light : .dark
                appearance = next
                if let id = activeDevice?.id { appearanceByDevice[id] = next }
                runAction(.setAppearance(next))
            }
            dockButton("camera.viewfinder", "Send Screenshot to Agents", hasBootedDevice && !isCapturing, captureToAsk)
            if let onCollapse {
                dockButton("arrow.down.right.and.arrow.up.left", "Collapse to Chat", true, onCollapse)
            }
            dockButton("xmark", "Close Device Dock", true, closeDock)
        }
        .padding(.horizontal, 6).frame(height: 34)
    }

    private var devicePicker: some View {
        let sorted = devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let (booted, available) = (sorted.filter(\.isBooted), sorted.filter { !$0.isBooted })
        return Menu {
            Group {
                if sorted.isEmpty {
                    Label(
                        isRefreshing ? "Scanning Devices…" : "No Devices Found",
                        systemImage: isRefreshing ? "arrow.clockwise" : "iphone.slash")
                } else {
                    if !booted.isEmpty { Section("Booted") { ForEach(booted, content: deviceRow) } }
                    if !available.isEmpty { Section("Available") { ForEach(available, content: deviceRow) } }
                }
                Divider()
                Button("Refresh Devices", systemImage: "arrow.clockwise") {
                    Task { await refreshDevices(forceRefresh: true) }
                }
                if let d = activeDevice, d.isBooted {
                    Button(role: canShutDown ? .destructive : nil) {
                        shutdownActiveDevice(d)
                    } label: {
                        Label(
                            !canShutDown && hasAgentLease
                                ? "Shut Down Device (Agent Active)" : "Shut Down Device",
                            systemImage: "power")
                    }
                    .disabled(!canShutDown)
                    .help(
                        Text(
                            canShutDown
                                ? "Shut down this Ohm-owned device."
                                : hasAgentLease
                                    ? "An agent holds the primary lease on this device."
                                    : "Ohm can only shut down devices it booted."))
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: 5) {
                if hasBootedDevice {
                    Circle()
                        .fill(OhmStatusTone.success.color)
                        .frame(width: 6, height: 6)
                        .fixedSize()
                } else {
                    Image(systemName: activeDevice.map(Self.symbolName(for:)) ?? "iphone")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Text(activeDevice?.name ?? "Devices")
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(
                isPickerHovered ? OrbitTokens.hoverFill(for: colorScheme) : .clear,
                in: OrbitSidebarMetrics.rowShape
            )
            .contentShape(OrbitSidebarMetrics.rowShape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .onHover { hovering in withAnimation(OrbitTokens.hoverFade) { isPickerHovered = hovering } }
    }

    private func deviceRow(_ d: OhmDeviceInfo) -> some View {
        Button(d.osVersion.map { "\(d.name) (\($0))" } ?? d.name, systemImage: Self.symbolName(for: d)) {
            selectDevice(d)
        }
    }

    private var surfaceArea: some View {
        ZStack(alignment: .bottom) {
            if let name = bootingName ?? pendingDeviceLabel {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(bootingName != nil ? "Booting \(name)…" : "Opening \(name)…")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let openError {
                ContentUnavailableView {
                    Label("Couldn’t Open Device", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(openError.message)
                } actions: {
                    if let onRetryOpen {
                        Button("Retry", systemImage: "arrow.clockwise") { onRetryOpen(openError.deviceID) }
                            .labelStyle(.titleAndIcon)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let device = activeDevice, device.isBooted, isVisible {
                let screenShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
                ZStack {
                    Color.black
                    OrbitDeviceSurfaceView(
                        controller: controller, device: device, isActive: isVisible,
                        onInputFeedback: { if !$0.ok, let note = $0.note { showStatus(note) } },
                        onContentSizeChange: { size in
                            guard contentSizeByDevice[device.id] != size else { return }
                            contentSizeByDevice[device.id] = size
                        }
                    )
                }
                .aspectRatio(
                    Self.aspectRatio(for: device, contentSize: contentSizeByDevice[device.id]),
                    contentMode: .fit
                )
                .clipShape(screenShape)
                .overlay {
                    screenShape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12), lineWidth: 0.75)
                }
                .shadow(
                    color: .black.opacity(colorScheme == .dark ? 0.40 : 0.14),
                    radius: colorScheme == .dark ? 12 : 8, y: 3
                )
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
            } else {
                ContentUnavailableView(
                    "No Device Open", systemImage: "iphone",
                    description: Text("Choose a simulator or emulator from the menu above.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let text = status?.text {
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule()).padding(10).transition(.opacity)
            }
        }
    }

    private var pendingDeviceLabel: String? {
        guard let pendingRequestedDeviceID else { return nil }
        return devices.first(where: { $0.id == pendingRequestedDeviceID })?.name ?? pendingRequestedDeviceID
    }

    private func dockButton(
        _ symbol: String, _ label: LocalizedStringKey, _ enabled: Bool, _ action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 24, height: 24)
        }
        .buttonStyle(SidebarActionStyle()).disabled(!enabled)
        .opacity(enabled ? 1 : OrbitTokens.inactiveControlOpacity).accessibilityLabel(label).help(Text(label))
    }

    // MARK: - Actions - Device Lifecycle

    private func perform(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { showStatus(error.localizedDescription) } }
    }

    private func refreshDevices(forceRefresh: Bool) async {
        isRefreshing = true
        defer { isRefreshing = false }
        let report = await controller.listDevices(forceRefresh: forceRefresh)
        await applyDiscoveryReport(report, allowAutoSelect: true)
    }

    private func applyDiscoveryReport(_ report: OhmDeviceDiscoveryReport, allowAutoSelect: Bool) async {
        devices = report.devices
        activeLeases = report.activeLeases
        if let id = activeDevice?.id, let updated = devices.first(where: { $0.id == id }) {
            activeDevice = updated
            canShutDown = await controller.canShutDown(deviceID: id, owner: Self.leaseOwner)
            let agentHoldsLease = activeLeases[id]?.contains(where: { $0 != Self.leaseOwner }) == true
            hasAgentLease = agentHoldsLease
            onAgentLeaseChange?(agentHoldsLease)
        } else if allowAutoSelect, activeDevice == nil, pendingRequestedDeviceID == nil, openError == nil,
            let b = devices.first(where: { $0.isBooted && $0.platform != .iosPhysical })
        {
            selectDevice(b)
        }
    }

    private func selectDevice(_ device: OhmDeviceInfo) {
        let previousID = activeDevice?.id
        perform {
            if let previousID, previousID != device.id {
                await controller.releaseLease(deviceID: previousID, owner: Self.leaseOwner)
            }
            if !device.isBooted { bootingName = device.name }
            defer { bootingName = nil }
            let result = try await controller.openOrAttach(id: device.id, owner: Self.leaseOwner, asViewer: true)
            lastLeaseRefreshID = nil
            activeDevice = result.device
        }
    }

    private func syncDeviceControls(for device: OhmDeviceInfo?) {
        guard let device else {
            appearance = .light
            orientationIndex = 0
            return
        }
        appearance = appearanceByDevice[device.id] ?? .light
        if let saved = orientationIndexByDevice[device.id] {
            orientationIndex = saved
        } else if let size = device.screenSize, size.width > size.height {
            orientationIndex = 1
        } else {
            orientationIndex = 0
        }
    }

    private func runAction(_ action: OhmDeviceAction) {
        guard let deviceID = activeDevice?.id else { return }
        perform {
            let result = try await controller.act(deviceID: deviceID, action: action, owner: Self.leaseOwner)
            if !result.ok, let note = result.note { showStatus(note) }
        }
    }

    private func captureToAsk() {
        guard let deviceID = activeDevice?.id else { return }
        isCapturing = true
        perform {
            defer { isCapturing = false }
            if await onSendScreenshotToAsk?(try await controller.screenshot(deviceID: deviceID)) == true {
                showStatus(String(localized: "Screenshot attached"))
            }
        }
    }

    private func shutdownActiveDevice(_ device: OhmDeviceInfo) {
        perform {
            try await controller.closeDevice(id: device.id, owner: Self.leaseOwner, forceShutdown: true)
            (activeDevice, canShutDown, hasAgentLease, lastLeaseRefreshID) = (nil, false, false, nil)
            await refreshDevices(forceRefresh: true)
        }
    }

    private func closeDock() {
        if onClose == nil, let id = activeDevice?.id {
            Task { await controller.releaseLease(deviceID: id, owner: Self.leaseOwner) }
        }
        onClose?()
    }

    private func showStatus(_ message: String) {
        nextStatusID &+= 1
        withAnimation(OrbitTokens.hoverFade) { status = (nextStatusID, message) }
    }

    private static func symbolName(for device: OhmDeviceInfo) -> String {
        switch device.platform {
        case .ios, .iosPhysical: device.name.localizedCaseInsensitiveContains("iPad") ? "ipad" : "iphone"
        case .android: "candybarphone"
        case .watchOS: "applewatch"
        case .tvOS: "appletv"
        case .visionOS: "visionpro"
        }
    }
}

/// Compact floating live preview card anchored on the bottom-right of Ask (or the window when Ask is closed).
/// Renders the real zero-copy `IOSurface` framebuffer non-interactively; clicking the card or Expand promotes
/// it into the full resizable interactive `OrbitDeviceDockView` side panel.
struct OrbitDeviceCompactPreviewCard: View {
    // MARK: - Static Variables

    private static let cardCornerRadius: CGFloat = 16
    private static let screenCornerRadius: CGFloat = 10
    private static let headerHeight: CGFloat = 28
    private static let screenPadding: CGFloat = 6
    private static let minCardWidth: CGFloat = 156

    // MARK: - Variables

    let controller: OhmDeviceController
    let activeDevice: OhmDeviceInfo?
    let isVisible: Bool
    let hasAgentLease: Bool
    var pendingRequestedDeviceID: String?
    var openError: (deviceID: String, message: String)?
    var onRetryOpen: ((String) -> Void)?
    let onExpand: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var contentSizeByDevice: [String: CGSize] = [:]

    private var hasBootedDevice: Bool { activeDevice?.isBooted == true }
    private var displayName: String { activeDevice?.name ?? pendingRequestedDeviceID ?? String(localized: "Device") }

    private var screenSize: CGSize {
        let ratio = OrbitDeviceDockView.aspectRatio(
            for: activeDevice, contentSize: activeDevice.flatMap { contentSizeByDevice[$0.id] })
        let maxW: CGFloat = ratio > 1.1 ? 228 : 156
        let maxH: CGFloat = ratio > 1.1 ? 140 : 252
        let width = min(maxW, maxH * ratio)
        let height = min(maxH, width / ratio)
        return CGSize(width: max(88, width.rounded()), height: max(88, height.rounded()))
    }

    private var cardWidth: CGFloat {
        max(Self.minCardWidth, screenSize.width + Self.screenPadding * 2)
    }

    // MARK: - Body

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
        let screenShape = RoundedRectangle(cornerRadius: Self.screenCornerRadius, style: .continuous)
        let screen = screenSize
        let isDark = colorScheme == .dark
        let shadowOpacity = isHovered ? (isDark ? 0.44 : 0.18) : (isDark ? 0.34 : 0.12)
        return VStack(spacing: 0) {
            headerBar
            previewBody(screen: screen, shape: screenShape)
                .frame(width: screen.width, height: screen.height)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Self.screenPadding)
                .padding(.bottom, Self.screenPadding)
        }
        .frame(width: cardWidth)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(cardShape)
        .overlay {
            cardShape.strokeBorder(
                Color.primary.opacity(isHovered ? (isDark ? 0.24 : 0.20) : 0.12),
                lineWidth: 0.75
            )
        }
        .shadow(color: .black.opacity(shadowOpacity), radius: isHovered ? 18 : 12, y: isHovered ? 7 : 4)
        .shadow(color: .black.opacity(isDark ? 0.24 : 0.06), radius: 3, y: 1)
        .contentShape(cardShape)
        .onHover { inside in withAnimation(OrbitTokens.hoverFade) { isHovered = inside } }
        .onTapGesture(perform: onExpand)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-device-compact-preview")
    }

    // MARK: - Actions

    private var headerBar: some View {
        HStack(spacing: 4) {
            if hasBootedDevice {
                Circle()
                    .fill(OhmStatusTone.success.color)
                    .frame(width: 6, height: 6)
                    .fixedSize()
            } else if pendingRequestedDeviceID != nil {
                ProgressView()
                    .controlSize(.mini)
                    .fixedSize()
            } else {
                Image(systemName: "iphone")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Text(verbatim: displayName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if hasBootedDevice, hasAgentLease {
                Text("Agent")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                    .fixedSize()
            }
            Spacer(minLength: 2)
            Button("Expand Device Simulator", systemImage: "arrow.up.left.and.arrow.down.right", action: onExpand)
                .labelStyle(.iconOnly)
                .buttonStyle(BrowserFieldButtonStyle(symbolSize: 9.5, size: CGSize(width: 20, height: 20)))
                .help(Text("Expand Device Simulator"))
                .accessibilityIdentifier("orbit-device-preview-expand")
            Button("Close Device Simulator", systemImage: "xmark", action: onClose)
                .labelStyle(.iconOnly)
                .buttonStyle(BrowserFieldButtonStyle(symbolSize: 9.5, size: CGSize(width: 20, height: 20)))
                .help(Text("Close Device Simulator"))
                .accessibilityIdentifier("orbit-device-preview-close")
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .frame(height: Self.headerHeight)
    }

    @ViewBuilder
    private func previewBody(screen: CGSize, shape: RoundedRectangle) -> some View {
        ZStack {
            Color.black
            if let openError {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let onRetryOpen {
                        Button("Retry") { onRetryOpen(openError.deviceID) }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11, weight: .medium))
                    }
                }
            } else if let device = activeDevice, device.isBooted, isVisible {
                OrbitDeviceSurfaceView(
                    controller: controller,
                    device: device,
                    isActive: isVisible,
                    isInteractive: false,
                    onContentSizeChange: { size in
                        guard contentSizeByDevice[device.id] != size else { return }
                        contentSizeByDevice[device.id] = size
                    }
                )
            } else {
                ProgressView()
                    .controlSize(.small)
                    .environment(\.colorScheme, .dark)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        }
    }
}
