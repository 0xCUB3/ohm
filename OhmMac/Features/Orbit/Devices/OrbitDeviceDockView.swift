import OhmAgentRuntime
import SwiftUI

/// Remote simulator or emulator streamed over an existing `AskTakeoverController` session.
struct OrbitDeviceRemoteContext {
    let sessionID: UUID
    let controller: AskTakeoverController
    let device: AskRemoteSurface
    let hostName: String
}

/// Single-window dock hosting a booted simulator or emulator without opening a separate OS window.
/// Serves both local devices and remote devices streamed from a paired Mac through the same bezel and controls.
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
    var remote: OrbitDeviceRemoteContext? = nil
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
    private var isRemote: Bool { remote != nil }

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

    /// Resolves a remote simulator's aspect ratio from its live stream size, preview thumbnail, or device metadata.
    static func aspectRatio(forRemote device: AskRemoteSurface, pictureSize: CGSize? = nil) -> CGFloat {
        if let pictureSize, pictureSize.width > 0, pictureSize.height > 0 {
            return pictureSize.width / pictureSize.height
        }
        if let aspect = device.aspect, aspect > 0 { return aspect }
        return device.title.localizedCaseInsensitiveContains("iPad") ? 3.0 / 4.0 : 9.0 / 19.5
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay { Color(nsColor: .separatorColor).opacity(0.6) }
            surfaceArea
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: isVisible && !isRemote) { if isVisible && !isRemote { await refreshDevices(forceRefresh: false) } }
        .task(id: isRemote ? nil : activeDevice?.id) {
            guard !isRemote else { return }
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
        Group {
            if let remote {
                remoteHeaderBar(remote)
            } else {
                localHeaderBar
            }
        }
        .padding(.horizontal, 6).frame(height: 34)
    }

    private func remoteHeaderBar(_ remote: OrbitDeviceRemoteContext) -> some View {
        let isLive =
            remote.controller.phase == .live && remote.controller.hasPicture && !remote.controller.isReconnecting
        let isBusy =
            remote.controller.phase == .idle || remote.controller.phase == .connecting
            || remote.controller.phase == .waitingForApproval || remote.controller.isReconnecting
            || (remote.controller.phase == .live && !remote.controller.hasPicture)
        return HStack(spacing: 2) {
            HStack(spacing: 5) {
                if isLive {
                    Circle()
                        .fill(OhmStatusTone.success.color)
                        .frame(width: 6, height: 6)
                        .fixedSize()
                } else if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                        .fixedSize()
                } else {
                    Image(systemName: remote.device.symbol)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Text(verbatim: remote.device.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Text(verbatim: remote.hostName)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("orbit-device-remote-title")
            if remote.device.isWorking {
                agentBadge
            }
            Spacer(minLength: 4)
            if remote.device.hasBackButton {
                dockButton("chevron.backward", "Back", remote.controller.acceptsInput) {
                    remote.controller.sendInputs(AskTakeoverInput.deviceBack)
                }
            }
            dockButton("house", "Home", remote.controller.acceptsInput) {
                remote.controller.sendInputs(AskTakeoverInput.deviceHome)
            }
            if let onCollapse {
                dockButton("arrow.down.right.and.arrow.up.left", "Collapse to Chat", true, onCollapse)
            }
            dockButton("xmark", "Close Device Dock", true, closeDock)
        }
    }

    private var localHeaderBar: some View {
        let isDark = appearance == .dark
        return HStack(spacing: 2) {
            devicePicker
            if hasBootedDevice, hasAgentLease {
                agentBadge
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
    }

    private var agentBadge: some View {
        Text("Agent")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
            .help(Text("An agent holds the primary lease on this device."))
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
            if let remote {
                remoteSurfaceArea(remote)
            } else if let name = bootingName ?? pendingDeviceLabel {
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
                bezel(aspectRatio: Self.aspectRatio(for: device, contentSize: contentSizeByDevice[device.id])) {
                    OrbitDeviceSurfaceView(
                        source: .local(controller: controller, device: device),
                        isActive: isVisible,
                        onInputFeedback: { if !$0.ok, let note = $0.note { showStatus(note) } },
                        onContentSizeChange: { size in
                            guard contentSizeByDevice[device.id] != size else { return }
                            contentSizeByDevice[device.id] = size
                        }
                    )
                }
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
        .accessibilityIdentifier("orbit-device-dock")
    }

    @ViewBuilder
    private func remoteSurfaceArea(_ remote: OrbitDeviceRemoteContext) -> some View {
        let takeover = remote.controller
        switch takeover.phase {
        case .stopped(let problem):
            ContentUnavailableView {
                Label(problem.title, systemImage: problem.symbol)
            } description: {
                VStack(spacing: 8) {
                    if let detail = problem.detail { Text(verbatim: detail) }
                    if problem.waitCondition != nil {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Waiting for \(remote.hostName)…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } actions: {
                if problem.isRetryable {
                    Button("Retry", systemImage: "arrow.clockwise") { takeover.retry() }
                        .labelStyle(.titleAndIcon)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .waitingForApproval:
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for approval on \(remote.hostName)…")
                    .font(.callout.weight(.medium))
                Text("Approve control in Ohm on \(remote.hostName).")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .idle, .connecting, .live, .switching:
            let ratio = Self.aspectRatio(
                forRemote: remote.device,
                pictureSize: takeover.hasPicture ? takeover.pictureSize : nil)
            bezel(aspectRatio: ratio) {
                if takeover.hasPicture && (takeover.phase == .live || takeover.isReconnecting) {
                    OrbitDeviceSurfaceView(
                        source: .remote(
                            controller: takeover, device: remote.device, hostName: remote.hostName),
                        isActive: isVisible
                    )
                    .opacity(takeover.isReconnecting ? 0.65 : 1)
                } else {
                    ZStack {
                        if remote.device.previewJPEG != nil {
                            OrbitAskRemotePreviewImage(surface: remote.device, symbolSize: 28, placeholderRingSize: 18)
                                .opacity(0.6)
                        }
                        ProgressView()
                            .controlSize(.small)
                            .environment(\.colorScheme, .dark)
                    }
                }
            }
            if takeover.isReconnecting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Reconnecting…").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .padding(10)
            } else if takeover.phase == .live && takeover.hasPicture && !takeover.isControlling {
                HStack(spacing: 8) {
                    Text("Control is paused").font(.caption).foregroundStyle(.secondary)
                    Button("Request Control") { takeover.setControlling(true) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                }
                .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .padding(10)
            }
        }
    }

    private func bezel<Content: View>(aspectRatio: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        let screenShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return ZStack {
            Color.black
            content()
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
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
        if !isRemote, onClose == nil, let id = activeDevice?.id {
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
    var remote: OrbitDeviceRemoteContext? = nil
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

    private var hasBootedDevice: Bool {
        if let remote {
            return remote.controller.phase == .live && remote.controller.hasPicture && !remote.controller.isReconnecting
        }
        return activeDevice?.isBooted == true
    }
    private var showsAgentBadge: Bool { remote?.device.isWorking ?? (hasBootedDevice && hasAgentLease) }
    private var displayName: String {
        remote?.device.title ?? activeDevice?.name ?? pendingRequestedDeviceID ?? String(localized: "Device")
    }
    private var isPending: Bool {
        if let remote {
            return remote.controller.phase == .idle || remote.controller.phase == .connecting
                || remote.controller.phase == .waitingForApproval || remote.controller.isReconnecting
                || (remote.controller.phase == .live && !remote.controller.hasPicture)
        }
        return pendingRequestedDeviceID != nil
    }

    private var screenSize: CGSize {
        let ratio =
            if let remote {
                OrbitDeviceDockView.aspectRatio(
                    forRemote: remote.device,
                    pictureSize: remote.controller.hasPicture ? remote.controller.pictureSize : nil)
            } else {
                OrbitDeviceDockView.aspectRatio(
                    for: activeDevice, contentSize: activeDevice.flatMap { contentSizeByDevice[$0.id] })
            }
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
        .orbitHairlineRim(in: cardShape)
        .orbitElevation(.popover)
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
            } else if isPending {
                ProgressView()
                    .controlSize(.mini)
                    .fixedSize()
            } else {
                Image(systemName: remote?.device.symbol ?? "iphone")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Text(verbatim: displayName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if let remote {
                Text(verbatim: remote.hostName)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if showsAgentBadge {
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
            if let remote {
                if case .stopped(let problem) = remote.controller.phase {
                    VStack(spacing: 6) {
                        Image(systemName: problem.symbol)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                        if problem.isRetryable {
                            Button("Retry") { remote.controller.retry() }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                } else if remote.controller.hasPicture
                    && (remote.controller.phase == .live || remote.controller.isReconnecting), isVisible
                {
                    OrbitDeviceSurfaceView(
                        source: .remote(
                            controller: remote.controller, device: remote.device, hostName: remote.hostName),
                        isActive: isVisible,
                        isInteractive: false
                    )
                    .opacity(remote.controller.isReconnecting ? 0.65 : 1)
                } else {
                    ZStack {
                        if remote.device.previewJPEG != nil {
                            OrbitAskRemotePreviewImage(surface: remote.device, symbolSize: 20, placeholderRingSize: 14)
                                .opacity(0.6)
                        }
                        ProgressView()
                            .controlSize(.small)
                            .environment(\.colorScheme, .dark)
                    }
                }
            } else if let openError {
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
                    source: .local(controller: controller, device: device),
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
