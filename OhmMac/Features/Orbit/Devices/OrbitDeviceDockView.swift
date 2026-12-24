import OhmAgentRuntime
import SwiftUI

/// Compact single-window dock hosting a booted simulator or emulator without opening a separate OS window.
/// Allocates zero surface handles, timers, or polling tasks when no device is open or the dock is hidden.
struct OrbitDeviceDockView: View {
    // MARK: - Static Variables

    private static let headerHeight: CGFloat = 34
    private static let leaseOwner = "orbit-device-dock"
    private static let orientations: [OhmDeviceOrientation] = [
        .portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight,
    ]

    // MARK: - Variables

    let controller: OhmDeviceController
    @Binding var activeDevice: OhmDeviceInfo?
    var isVisible: Bool = true
    var onSendScreenshotToAsk: ((OhmDeviceScreenshotResult) -> Void)?
    var onClose: (() -> Void)?

    @State private var devices: [OhmDeviceInfo] = []
    @State private var isRefreshing = false
    @State private var isBooting = false
    @State private var bootingName: String?
    @State private var isCapturing = false
    @State private var orientationIndex = 0
    @State private var appearance: OhmDeviceAppearance = .light
    @State private var statusMessage: String?
    @State private var statusTask: Task<Void, Never>?

    private var hasBootedDevice: Bool { activeDevice?.isBooted == true }
    private var bootedDevices: [OhmDeviceInfo] {
        devices.filter(\.isBooted).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private var availableDevices: [OhmDeviceInfo] {
        devices.filter { !$0.isBooted }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay { Color(nsColor: .separatorColor).opacity(0.6) }
            surfaceArea
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: isVisible) {
            guard isVisible else { return clearStatusTask() }
            await refreshDevices(forceRefresh: false)
        }
        .onDisappear(perform: clearStatusTask)
    }

    // MARK: - Actions - Chrome

    private var headerBar: some View {
        HStack(spacing: 2) {
            devicePicker
            Spacer(minLength: 4)
            dockIconButton("house", label: "Home", isEnabled: hasBootedDevice) { runAction(.button(.home)) }
            dockIconButton("rotate.right", label: "Rotate", isEnabled: hasBootedDevice) {
                orientationIndex = (orientationIndex + 1) % Self.orientations.count
                runAction(.rotate(Self.orientations[orientationIndex]))
            }
            dockIconButton(
                appearance == .dark ? "sun.max" : "moon",
                label: appearance == .dark ? "Light Appearance" : "Dark Appearance",
                isEnabled: hasBootedDevice
            ) {
                appearance = appearance == .dark ? .light : .dark
                runAction(.setAppearance(appearance))
            }
            dockIconButton(
                "camera.viewfinder", label: "Send Screenshot to Ask",
                isEnabled: hasBootedDevice && !isCapturing, action: captureScreenshotToAsk)
            dockIconButton("xmark", label: "Close Device Dock", isEnabled: true, action: closeDock)
        }
        .padding(.horizontal, 6)
        .frame(height: Self.headerHeight)
    }

    private var devicePicker: some View {
        Menu {
            deviceMenuContent.labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: activeDevice.map(Self.symbolName(for:)) ?? "iphone")
                    .font(.system(size: 11.5, weight: .medium))
                if activeDevice?.isBooted == true {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                }
                Text(activeDevice?.name ?? "Devices").lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 6)
            .frame(height: 24)
            .contentShape(OrbitSidebarMetrics.rowShape)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var deviceMenuContent: some View {
        if devices.isEmpty {
            Label(
                isRefreshing ? "Scanning Devices…" : "No Devices Found",
                systemImage: isRefreshing ? "arrow.clockwise" : "iphone.slash")
        } else {
            if !bootedDevices.isEmpty {
                Section("Booted") {
                    ForEach(bootedDevices) { deviceRow($0) }.labelStyle(.titleAndIcon)
                }
            }
            if !availableDevices.isEmpty {
                Section("Available") {
                    ForEach(availableDevices) { deviceRow($0) }.labelStyle(.titleAndIcon)
                }
            }
        }
        Divider()
        Button {
            Task { await refreshDevices(forceRefresh: true) }
        } label: {
            Label("Refresh Devices", systemImage: "arrow.clockwise")
        }
        if let activeDevice, activeDevice.isBooted {
            Button(role: .destructive) {
                shutdownActiveDevice(activeDevice)
            } label: {
                Label("Shut Down Device", systemImage: "power")
            }
        }
    }

    private func deviceRow(_ device: OhmDeviceInfo) -> some View {
        Button {
            selectDevice(device)
        } label: {
            Label(Self.menuTitle(for: device), systemImage: Self.symbolName(for: device))
        }
    }

    @ViewBuilder
    private var surfaceArea: some View {
        ZStack(alignment: .bottom) {
            if isBooting {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Booting \(bootingName ?? "device")…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let device = activeDevice, device.isBooted, isVisible {
                OrbitDeviceSurfaceView(
                    controller: controller, device: device, isActive: isVisible,
                    onInputFeedback: { if !$0.ok, let note = $0.note { showStatus(note) } }
                )
                .padding(OrbitTokens.bezel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
            } else {
                ContentUnavailableView(
                    "No Device Open", systemImage: "iphone",
                    description: Text("Choose a simulator or emulator from the menu above.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
                    .transition(.opacity)
            }
        }
    }

    private func dockIconButton(
        _ systemImage: String, label: LocalizedStringKey, isEnabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(SidebarActionStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : OrbitTokens.inactiveControlOpacity)
        .accessibilityLabel(label)
        .help(Text(label))
    }

    // MARK: - Actions - Device Lifecycle

    private func refreshDevices(forceRefresh: Bool) async {
        isRefreshing = true
        defer { isRefreshing = false }
        let report = await controller.listDevices(forceRefresh: forceRefresh)
        devices = report.devices
        if let current = activeDevice, let updated = report.devices.first(where: { $0.id == current.id }) {
            activeDevice = updated
        }
    }

    private func selectDevice(_ device: OhmDeviceInfo) {
        let previousID = activeDevice?.id
        Task {
            if let previousID, previousID != device.id {
                await controller.releaseLease(deviceID: previousID, owner: Self.leaseOwner)
            }
            if !device.isBooted {
                isBooting = true
                bootingName = device.name
            }
            defer {
                isBooting = false
                bootingName = nil
            }
            do {
                activeDevice = try await controller.openDevice(id: device.id, owner: Self.leaseOwner).device
                await refreshDevices(forceRefresh: true)
            } catch {
                showStatus(error.localizedDescription)
            }
        }
    }

    private func runAction(_ action: OhmDeviceAction) {
        guard let deviceID = activeDevice?.id else { return }
        Task {
            do {
                let result = try await controller.act(deviceID: deviceID, action: action)
                if !result.ok, let note = result.note { showStatus(note) }
            } catch {
                showStatus(error.localizedDescription)
            }
        }
    }

    private func captureScreenshotToAsk() {
        guard let deviceID = activeDevice?.id else { return }
        isCapturing = true
        Task {
            defer { isCapturing = false }
            do {
                let shot = try await controller.screenshot(deviceID: deviceID)
                onSendScreenshotToAsk?(shot)
                showStatus("Screenshot attached")
            } catch {
                showStatus(error.localizedDescription)
            }
        }
    }

    private func shutdownActiveDevice(_ device: OhmDeviceInfo) {
        Task {
            await controller.closeDevice(id: device.id, owner: Self.leaseOwner, forceShutdown: true)
            activeDevice = nil
            await refreshDevices(forceRefresh: true)
        }
    }

    private func closeDock() {
        if let deviceID = activeDevice?.id {
            Task { await controller.releaseLease(deviceID: deviceID, owner: Self.leaseOwner) }
        }
        onClose?()
    }

    private func clearStatusTask() {
        statusTask?.cancel()
        statusTask = nil
    }

    private func showStatus(_ message: String) {
        clearStatusTask()
        withAnimation(OrbitTokens.hoverFade) { statusMessage = message }
        statusTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(OrbitTokens.hoverFade) { statusMessage = nil }
        }
    }

    // MARK: - Actions - Presentation

    private static func symbolName(for device: OhmDeviceInfo) -> String {
        switch device.platform {
        case .ios, .iosPhysical: device.name.localizedCaseInsensitiveContains("iPad") ? "ipad" : "iphone"
        case .android: "candybarphone"
        case .watchOS: "applewatch"
        case .tvOS: "appletv"
        case .visionOS: "visionpro"
        }
    }

    private static func menuTitle(for device: OhmDeviceInfo) -> String {
        device.osVersion.map { "\(device.name) (\($0))" } ?? device.name
    }
}
