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
    var onSendScreenshotToAsk: ((OhmDeviceScreenshotResult) -> Bool)?
    var onClose: (() -> Void)?

    @State private var devices: [OhmDeviceInfo] = []
    @State private var isRefreshing = false
    @State private var bootingName: String?
    @State private var isCapturing = false
    @State private var orientationIndex = 0
    @State private var appearance: OhmDeviceAppearance = .light
    @State private var status: (id: Int, text: String)?
    @State private var nextStatusID = 0
    @State private var canShutDown = false
    private var hasBootedDevice: Bool { activeDevice?.isBooted == true }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay { Color(nsColor: .separatorColor).opacity(0.6) }
            surfaceArea
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: isVisible) { if isVisible { await refreshDevices(forceRefresh: false) } }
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
            Spacer(minLength: 4)
            dockButton("house", "Home", hasBootedDevice) { runAction(.button(.home)) }
            if activeDevice?.platform.isAndroid == true {
                dockButton("rotate.right", "Rotate", hasBootedDevice) {
                    orientationIndex = (orientationIndex + 1) % Self.orientations.count
                    runAction(.rotate(Self.orientations[orientationIndex]))
                }
            }
            dockButton(isDark ? "sun.max" : "moon", isDark ? "Light Appearance" : "Dark Appearance", hasBootedDevice) {
                appearance = isDark ? .light : .dark
                runAction(.setAppearance(appearance))
            }
            dockButton("camera.viewfinder", "Send Screenshot to Ask", hasBootedDevice && !isCapturing, captureToAsk)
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
                if let d = activeDevice, d.isBooted, canShutDown {
                    Button("Shut Down Device", systemImage: "power", role: .destructive) { shutdownActiveDevice(d) }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: activeDevice.map(Self.symbolName(for:)) ?? "iphone")
                    .font(.system(size: 11.5, weight: .medium))
                if hasBootedDevice { Circle().fill(Color.green).frame(width: 6, height: 6) }
                Text(activeDevice?.name ?? "Devices").lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 6).frame(height: 24).contentShape(OrbitSidebarMetrics.rowShape)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
    }

    private func deviceRow(_ d: OhmDeviceInfo) -> some View {
        Button(d.osVersion.map { "\(d.name) (\($0))" } ?? d.name, systemImage: Self.symbolName(for: d)) {
            selectDevice(d)
        }
    }

    private var surfaceArea: some View {
        ZStack(alignment: .bottom) {
            if let bootingName {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Booting \(bootingName)…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let device = activeDevice, device.isBooted, isVisible {
                OrbitDeviceSurfaceView(
                    controller: controller, device: device, isActive: isVisible,
                    onInputFeedback: { if !$0.ok, let note = $0.note { showStatus(note) } }
                )
                .padding(OrbitTokens.bezel).frame(maxWidth: .infinity, maxHeight: .infinity)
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
        devices = await controller.listDevices(forceRefresh: forceRefresh).devices
        if let id = activeDevice?.id, let updated = devices.first(where: { $0.id == id }) {
            activeDevice = updated
            canShutDown = await controller.canShutDown(deviceID: id, owner: Self.leaseOwner)
        } else if activeDevice == nil, let b = devices.first(where: { $0.isBooted && $0.platform != .iosPhysical }) {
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
            activeDevice = result.device
            canShutDown = await controller.canShutDown(deviceID: result.device.id, owner: Self.leaseOwner)
            await refreshDevices(forceRefresh: true)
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
            if onSendScreenshotToAsk?(try await controller.screenshot(deviceID: deviceID)) == true {
                showStatus("Screenshot attached")
            }
        }
    }

    private func shutdownActiveDevice(_ device: OhmDeviceInfo) {
        perform {
            try await controller.closeDevice(id: device.id, owner: Self.leaseOwner, forceShutdown: true)
            (activeDevice, canShutDown) = (nil, false)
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
