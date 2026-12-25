import CoreGraphics
import Foundation
import Testing

@testable import OhmAgentRuntime

@Suite("OhmDeviceController")
struct OhmDeviceControllerTests {
    // MARK: - Actions - Parsing

    @Test("Parses simctl JSON across Apple simulator platforms and skips unavailable entries")
    func parsesSimctlJSON() {
        let json = """
            {
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-2": [
                  {
                    "udid": "AAA-111",
                    "name": "iPhone 16 Pro",
                    "state": "Booted",
                    "isAvailable": true,
                    "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro"
                  },
                  {
                    "udid": "AAA-222",
                    "name": "Old iPhone",
                    "state": "Shutdown",
                    "isAvailable": false
                  }
                ],
                "com.apple.CoreSimulator.SimRuntime.watchOS-11-2": [
                  { "udid": "BBB-111", "name": "Apple Watch", "state": "Shutdown", "isAvailable": true }
                ],
                "com.apple.CoreSimulator.SimRuntime.tvOS-18-2": [
                  { "udid": "CCC-111", "name": "Apple TV", "state": "Shutdown", "isAvailable": true }
                ],
                "com.apple.CoreSimulator.SimRuntime.xrOS-2-2": [
                  { "udid": "DDD-111", "name": "Vision Pro", "state": "Shutdown", "isAvailable": true }
                ]
              }
            }
            """
        let devices = OhmDeviceController.parseSimctlDevices(Data(json.utf8))
        #expect(devices.count == 4)
        #expect(devices.first { $0.udid == "AAA-111" }?.platform == .ios)
        #expect(devices.first { $0.udid == "AAA-111" }?.isBooted == true)
        #expect(devices.first { $0.udid == "AAA-111" }?.osVersion == "18.2")
        #expect(devices.first { $0.udid == "BBB-111" }?.platform == .watchOS)
        #expect(devices.first { $0.udid == "CCC-111" }?.platform == .tvOS)
        #expect(devices.first { $0.udid == "DDD-111" }?.platform == .visionOS)
        #expect(devices.contains { $0.udid == "AAA-222" } == false)
    }

    @Test("Parses devicectl JSON supporting both modern properties and legacy keys")
    func parsesDevicectlJSON() {
        let json = """
            {
              "result": {
                "devices": [
                  {
                    "identifier": "UUID-1",
                    "properties": {
                      "hardware": { "reality": "physical", "marketingName": "iPhone 17 Pro", "udid": "0000-PHYS" },
                      "software": { "osVersionNumber": "27.4" },
                      "state": { "name": "Alex Phone", "bootState": "booted" },
                      "connection": { "pairingState": "paired" }
                    }
                  },
                  {
                    "identifier": "UUID-2",
                    "hardwareProperties": { "reality": "physical", "productType": "iPhone16,1", "udid": "0000-LEG" },
                    "deviceProperties": { "name": "Legacy Phone", "osVersionNumber": "18.0", "bootState": "shutdown" },
                    "connectionProperties": { "pairingState": "paired" }
                  },
                  {
                    "identifier": "UUID-3",
                    "properties": {
                      "hardware": { "reality": "simulated", "udid": "SIM-IGNORE" }
                    }
                  }
                ]
              }
            }
            """
        let devices = OhmDeviceController.parseDevicectlDevices(Data(json.utf8))
        #expect(devices.count == 2)
        #expect(devices[0].id == "0000-PHYS")
        #expect(devices[0].platform == .iosPhysical)
        #expect(devices[0].state == .connected)
        #expect(devices[0].osVersion == "27.4")
        #expect(devices[1].id == "0000-LEG")
        #expect(devices[1].state == .available)
    }

    @Test("Parses adb devices and emulator AVDs and handles missing Android SDK gracefully")
    func parsesAndroidDiscovery() async {
        let adbOut = """
            List of devices attached
            emulator-5554          device product:sdk_gphone model:Pixel_8_Pro device:emu64a transport_id:1
            R58N12345              offline transport_id:2
            """
        let running = OhmDeviceController.parseAdbDevices(adbOut)
        #expect(running.count == 2)
        #expect(running[0].id == "emulator-5554")
        #expect(running[0].name == "Pixel 8 Pro")
        #expect(running[0].isBooted == true)
        #expect(running[0].isPhysical == false)
        #expect(running[1].state == .disconnected)
        #expect(running[1].isPhysical == true)

        let avds = OhmDeviceController.parseEmulatorAVDs(
            "INFO    | Checking\nPixel_8_Pro\nMedium_Phone\n",
            excluding: ["Pixel_8_Pro"])
        #expect(avds.count == 1)
        #expect(avds[0].id == "avd:Medium_Phone")
        #expect(avds[0].state == .shutdown)

        let missing = OhmDeviceController.resolveAndroidToolchain(
            candidateRoots: ["/nonexistent/sdk"], pathEnv: "", fileExists: { _ in false })
        #expect(missing.isAvailable == false)

        let controller = OhmDeviceController(
            runDirectoryURL: tempDir(),
            commandRunner: { _, _, _ in OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 1) },
            fileExists: { _ in false })
        let report = await controller.listDevices(forceRefresh: true, includePhysical: false)
        #expect(report.androidAvailable == false)
        #expect(report.xcodeAvailable == false)
        #expect(report.devices.isEmpty)
    }

    // MARK: - Actions - AX Tree & Diff

    @Test("Parses Android uiautomator XML into compact ref tree and diffs subsequent snapshots")
    func androidXMLAndDiff() {
        var bridge = OhmDeviceAXBridge()
        let firstXML = """
            UI hierchary dumped to: /dev/tty
            <?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
            <hierarchy rotation="0">
              <node index="0" class="android.widget.FrameLayout" bounds="[0,0][1080,2400]">
                <node text="Welcome" class="android.widget.TextView" bounds="[100,200][500,260]" />
                <node text="Email" class="android.widget.EditText" clickable="true" focusable="true" bounds="[100,320][980,440]" />
                <node text="Sign In" class="android.widget.Button" clickable="true" bounds="[100,500][980,620]" />
                <node content-desc="Logo" class="android.widget.ImageView" bounds="[400,60][680,180]" />
                <node text="Keep signed in" class="android.widget.CheckBox" checkable="true" checked="true" bounds="[100,650][600,720]" />
              </node>
            </hierarchy>
            """
        let snap1 = bridge.parseAndroidHierarchy(firstXML, deviceID: "emulator-5554")
        #expect(snap1.isDiff == false)
        #expect(snap1.elements.count == 5)
        #expect(snap1.text.contains("e3 button \"Sign In\" (100,500 880x120)"))
        #expect(snap1.element(ref: "e3")?.center == CGPoint(x: 540, y: 560))
        #expect(snap1.element(ref: "e5")?.value == "checked")

        // Second snapshot with one changed button label emits a compact diff.
        let secondXML = firstXML.replacingOccurrences(of: "Sign In", with: "Continue")
        let snap2 = bridge.parseAndroidHierarchy(secondXML, deviceID: "emulator-5554")
        #expect(snap2.isDiff == true)
        #expect(snap2.unchangedCount == 4)
        #expect(snap2.text.contains("~ e3 button \"Continue\""))
        #expect(!snap2.text.contains("Welcome"))

        // Interactive-only drops static text & image nodes.
        let interactive = bridge.parseAndroidHierarchy(
            firstXML, deviceID: "emu-interactive", interactiveOnly: true)
        #expect(interactive.elements.count == 3)
        let allInteractive = interactive.elements.allSatisfy(\.isInteractive)
        #expect(allInteractive)
    }

    @Test("Enforces 32-entry adaptive depth cache cap")
    func depthCacheCap() {
        var bridge = OhmDeviceAXBridge()
        for idx in 0..<40 {
            bridge.recordDepth(for: "dev-\(idx)", requestedCap: 20, truncated: idx == 39)
        }
        #expect(bridge.cachedDepthEntriesCount() == OhmDeviceAXBridge.depthCacheLimit)
        #expect(bridge.effectiveDepthCap(for: "dev-39", requested: nil) == 18)
        #expect(bridge.effectiveDepthCap(for: "dev-0", requested: nil) == OhmDeviceAXBridge.defaultMaxDepth)
    }

    // MARK: - Actions - Ref Resolution & Acting

    @Test("Resolves snapshot refs to center coordinates for Android act calls")
    func refResolutionInAct() async throws {
        var captured: [[String]] = []
        let tracker = CommandTracker()
        let xml = """
            <?xml version='1.0' encoding='UTF-8' ?>
            <hierarchy rotation="0">
              <node text="Submit" class="android.widget.Button" clickable="true" bounds="[180,620][380,668]" />
            </hierarchy>
            """
        let controllerWithAdb = OhmDeviceController(
            runDirectoryURL: tempDir(),
            commandRunner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args == ["devices", "-l"] {
                    return OhmCommandOutput(
                        stdout: Data("List of devices attached\nemulator-5554 device model:Pixel_8\n".utf8),
                        stderr: Data(), exitCode: 0)
                }
                if args.contains("uiautomator") {
                    return OhmCommandOutput(stdout: Data(xml.utf8), stderr: Data(), exitCode: 0)
                }
                return OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 0)
            },
            fileExists: { $0.hasSuffix("/adb") })
        _ = try await controllerWithAdb.snapshot(deviceID: "emulator-5554")
        let result = try await controllerWithAdb.act(deviceID: "emulator-5554", action: .tap(ref: "e1"))
        #expect(result.ok == true)
        #expect(result.resolvedPoint == CGPoint(x: 280, y: 644))
        captured = await tracker.commands
        #expect(captured.contains { $0.suffix(4) == ["input", "tap", "280", "644"] })
    }

    // MARK: - Actions - Locking & Idle Leases

    @Test("Reclaims stale PID lock files and rejects contention from live processes")
    func lockContentionAndStaleReclaim() async throws {
        let dir = tempDir()
        let devID = "TEST-UDID-LOCK"
        let staleController = OhmDeviceController(
            runDirectoryURL: dir,
            commandRunner: { _, _, _ in OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 0) },
            isProcessAlive: { $0 == 9999 },
            currentPID: 1001)
        let lockURL = await staleController.lockFileURL(for: devID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Live PID 9999 holds the lock -> throws deviceLocked.
        let liveLock = #"{"pid":9999,"owner":"other","acquiredAt":0}"#
        try Data(liveLock.utf8).write(to: lockURL)
        await #expect(throws: OhmDeviceError.deviceLocked(deviceID: devID, ownerPID: 9999, lockPath: lockURL.path)) {
            try await staleController.acquireLock(for: devID, owner: "agent-a")
        }

        // Dead PID 4242 -> stale lock is reclaimed cleanly.
        let deadLock = #"{"pid":4242,"owner":"crashed","acquiredAt":0}"#
        try Data(deadLock.utf8).write(to: lockURL)
        let acquiredPath = try await staleController.acquireLock(for: devID, owner: "agent-a")
        #expect(acquiredPath == lockURL.path)
        await staleController.releaseLock(for: devID)
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test("Idle auto-shutdown stops Ohm-booted devices and leaves user-booted devices running")
    func idleLeaseAutoShutdown() async throws {
        let tracker = CommandTracker()
        let clock = TestClock()
        let simJSON = """
            {
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-2": [
                  { "udid": "OWNED-1", "name": "Owned Sim", "state": "Shutdown", "isAvailable": true },
                  { "udid": "USER-1", "name": "User Sim", "state": "Booted", "isAvailable": true }
                ]
              }
            }
            """
        let controller = OhmDeviceController(
            runDirectoryURL: tempDir(),
            idleTimeoutSeconds: 600,
            commandRunner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args.contains("list") {
                    return OhmCommandOutput(stdout: Data(simJSON.utf8), stderr: Data(), exitCode: 0)
                }
                return OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 0)
            },
            now: { clock.current },
            isProcessAlive: { _ in false })

        let owned = try await controller.openDevice(id: "OWNED-1", owner: "chat-1")
        #expect(owned.bootedByOhm == true)
        #expect(owned.wasAlreadyBooted == false)

        let user = try await controller.openDevice(id: "USER-1", owner: "chat-2")
        #expect(user.bootedByOhm == false)
        #expect(user.wasAlreadyBooted == true)

        await controller.releaseLease(deviceID: "OWNED-1", owner: "chat-1")
        await controller.releaseLease(deviceID: "USER-1", owner: "chat-2")

        // Before idle timeout, nothing shuts down.
        clock.advance(by: 300)
        await controller.reapIdleDevices()
        let midCalls = await tracker.commands
        #expect(!midCalls.contains { $0.contains("shutdown") })

        // Past idle timeout, ONLY Ohm-booted device shuts down.
        clock.advance(by: 301)
        await controller.reapIdleDevices()
        let finalCalls = await tracker.commands
        #expect(finalCalls.contains { $0.contains("shutdown") && $0.contains("OWNED-1") })
        #expect(!finalCalls.contains { $0.contains("shutdown") && $0.contains("USER-1") })

        // Prebooted device lease is cleaned up when empty and closeDevice never force-shuts it down.
        #expect(await controller.hasActiveLease(for: "USER-1") == false)
        await controller.closeDevice(id: "USER-1", owner: "chat-2", forceShutdown: true)
        let afterClose = await tracker.commands
        #expect(!afterClose.contains { $0.contains("shutdown") && $0.contains("USER-1") })
    }

    @Test("Shared controller enforces same-PID cross-owner lease exclusivity and re-entrant same-owner locks")
    func sharedLeaseExclusivity() async throws {
        let dir = tempDir()
        let devID = "SHARED-LOCK-DEV"
        let controller = OhmDeviceController(
            runDirectoryURL: dir,
            commandRunner: { _, _, _ in OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 0) },
            isProcessAlive: { _ in true },
            currentPID: getpid())
        let lockURL = await controller.lockFileURL(for: devID)

        let first = try await controller.acquireLock(for: devID, owner: "dock")
        #expect(first == lockURL.path)
        // Same owner is re-entrant.
        let again = try await controller.acquireLock(for: devID, owner: "dock")
        #expect(again == lockURL.path)
        // Different owner in the same PID is rejected.
        await #expect(
            throws: OhmDeviceError.deviceLocked(deviceID: devID, ownerPID: getpid(), lockPath: lockURL.path)
        ) {
            try await controller.acquireLock(for: devID, owner: "agent-chat")
        }
        // Wrong owner cannot release the held lock.
        await controller.releaseLock(for: devID, owner: "agent-chat")
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
        // Right owner releases lock cleanly.
        await controller.releaseLock(for: devID, owner: "dock")
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))
        // Verify process-wide singleton exists.
        _ = OhmDeviceController.shared
    }

    @Test("Maps normalized 0...1 coordinates using real wm size and rejects unknown pixel scale")
    func normalizedCoordinateMapping() async throws {
        #expect(
            OhmDeviceController.parseAndroidWMSize("Physical size: 1080x2400\n") == CGSize(width: 1080, height: 2400))
        #expect(
            OhmDeviceController.parseAndroidWMSize("Physical size: 1080x2400\nOverride size: 720x1600\n")
                == CGSize(width: 720, height: 1600))
        #expect(
            OhmDeviceController.resolveNormalizedPoint(x: 100, y: 200, xNorm: nil, yNorm: nil, screenSize: nil) == nil)
        #expect(
            OhmDeviceController.resolveNormalizedPoint(
                x: nil, y: nil, xNorm: 1.5, yNorm: -0.2, screenSize: nil) == CGPoint(x: 1, y: 0))

        let tracker = CommandTracker()
        let controller = OhmDeviceController(
            runDirectoryURL: tempDir(),
            commandRunner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args == ["devices", "-l"] {
                    return OhmCommandOutput(
                        stdout: Data("List of devices attached\nemulator-5554 device model:Pixel_8\n".utf8),
                        stderr: Data(), exitCode: 0)
                }
                if args.suffix(2) == ["wm", "size"] {
                    return OhmCommandOutput(
                        stdout: Data("Physical size: 1000x2000\n".utf8), stderr: Data(), exitCode: 0)
                }
                return OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 0)
            },
            fileExists: { $0.hasSuffix("/adb") })

        _ = try await controller.act(deviceID: "emulator-5554", action: .tap(xNorm: 0.5, yNorm: 0.25))
        _ = try await controller.act(
            deviceID: "emulator-5554",
            action: .swipe(durationMs: 250, xNorm: 0.1, yNorm: 0.8, endXNorm: 0.9, endYNorm: 0.2))
        let cmds = await tracker.commands
        // Second action uses cached wm size (no repeated `devices -l` or `wm size` scans).
        #expect(cmds.filter { $0.suffix(2) == ["devices", "-l"] }.count == 1)
        #expect(cmds.filter { $0.suffix(2) == ["wm", "size"] }.count == 1)
        #expect(cmds.contains { $0.suffix(4) == ["input", "tap", "500", "500"] })
        #expect(cmds.contains { $0.suffix(7) == ["input", "swipe", "100", "1599", "899", "400", "250"] })
    }

    @Test("Escapes Android shell arguments, maps logical keys, and validates packages")
    func androidShellEscapingAndKeys() async throws {
        #expect(OhmDeviceController.androidShellQuote("a&b 'c'") == "'a&b '\\''c'\\'''")
        #expect(OhmDeviceController.androidInputTextArgument("hi there & 'ok'") == "'hi%sthere%s&%s'\\''ok'\\'''")
        #expect(OhmDeviceController.resolveAndroidKeycode("return") == "KEYCODE_ENTER")
        #expect(OhmDeviceController.resolveAndroidKeycode("backspace") == "KEYCODE_DEL")
        #expect(OhmDeviceController.resolveAndroidKeycode("escape") == "KEYCODE_ESCAPE")
        #expect(OhmDeviceController.resolveAndroidKeycode("up") == "KEYCODE_DPAD_UP")
        #expect(OhmDeviceController.resolveAndroidKeycode("space") == "KEYCODE_SPACE")
        #expect(OhmDeviceController.resolveAndroidKeycode("home") == "KEYCODE_HOME")
        #expect(OhmDeviceController.resolveAndroidKeycode("lock") == "KEYCODE_POWER")
        #expect(OhmDeviceController.resolveAndroidKeycode("KEYCODE_ENTER; rm -rf /") == nil)
        #expect(OhmDeviceController.validateAndroidPackageName("com.example.app") == true)
        #expect(OhmDeviceController.validateAndroidPackageName("com.example; id") == false)

        let tracker = CommandTracker()
        let controller = OhmDeviceController(
            runDirectoryURL: tempDir(),
            commandRunner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args == ["devices", "-l"] {
                    return OhmCommandOutput(
                        stdout: Data("List of devices attached\nemulator-5554 device model:Pixel_8\n".utf8),
                        stderr: Data(), exitCode: 0)
                }
                return OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 0)
            },
            fileExists: { $0.hasSuffix("/adb") })
        _ = try await controller.act(deviceID: "emulator-5554", action: .openURL("https://example.com/?a=1&b=2"))
        _ = try await controller.act(deviceID: "emulator-5554", action: .type(text: "hello world & 'you'"))
        _ = try await controller.act(deviceID: "emulator-5554", action: .key(code: "return"))
        let cmds = await tracker.commands
        #expect(cmds.contains { $0.last == "'https://example.com/?a=1&b=2'" })
        #expect(cmds.contains { $0.last == "'hello%sworld%s&%s'\\''you'\\'''" })
        #expect(cmds.contains { $0.suffix(3) == ["input", "keyevent", "KEYCODE_ENTER"] })

        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "emulator-5554", action: .launchApp(bundleID: "com.bad;reboot"))
        }
    }

    @Test("Isolates includePhysical discovery cache and rejects physical Apple HID actions")
    func includePhysicalCacheAndRejection() async throws {
        let adbOut = """
            List of devices attached
            emulator-5554 device model:Pixel_8
            R58N12345 device model:Galaxy_S24
            """
        let dcJSON = """
            {
              "result": {
                "devices": [
                  {
                    "identifier": "UUID-1",
                    "properties": {
                      "hardware": { "reality": "physical", "marketingName": "iPhone 17", "udid": "PHYS-IOS" },
                      "software": { "osVersionNumber": "27.0" },
                      "state": { "name": "Alex Phone", "bootState": "booted" },
                      "connection": { "pairingState": "paired" }
                    }
                  }
                ]
              }
            }
            """
        let controller = OhmDeviceController(
            runDirectoryURL: tempDir(),
            commandRunner: { exe, args, _ in
                if args.contains("devicectl"), let idx = args.firstIndex(of: "--json-output"), idx + 1 < args.count {
                    try? Data(dcJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                    return OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 0)
                }
                if args == ["devices", "-l"] {
                    return OhmCommandOutput(stdout: Data(adbOut.utf8), stderr: Data(), exitCode: 0)
                }
                return OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 1)
            },
            fileExists: { $0.hasSuffix("/adb") })

        let withPhysical = await controller.listDevices(forceRefresh: true, includePhysical: true)
        #expect(withPhysical.devices.contains { $0.id == "PHYS-IOS" })
        #expect(withPhysical.devices.contains { $0.id == "R58N12345" })
        #expect(withPhysical.devices.contains { $0.id == "emulator-5554" })

        let simOnly = await controller.listDevices(forceRefresh: false, includePhysical: false)
        #expect(!simOnly.devices.contains { $0.id == "PHYS-IOS" })
        #expect(!simOnly.devices.contains { $0.id == "R58N12345" })
        #expect(simOnly.devices.contains { $0.id == "emulator-5554" })

        // Physical Apple devices must never route into SimulatorHIDBridge or CoreSimulator snapshots.
        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "PHYS-IOS", action: .tap(xNorm: 0.5, yNorm: 0.5))
        }
        await #expect(throws: OhmDeviceError.self) {
            try await controller.snapshot(deviceID: "PHYS-IOS")
        }
    }

    @Test("Matches newly booted Android AVD by exact serial and emu avd name")
    func androidBootMatchesExactAVD() async throws {
        #expect(OhmDeviceController.parseAdbAVDName("Pixel_8_Pro\r\nOK\r\n") == "Pixel_8_Pro")
        let pollCounter = TestCounter()
        let controller = OhmDeviceController(
            runDirectoryURL: tempDir(),
            commandRunner: { _, args, _ in
                if args == ["devices", "-l"] {
                    let count = await pollCounter.next()
                    let base = "List of devices attached\nemulator-5554 device model:Other_AVD\n"
                    if count <= 2 { return OhmCommandOutput(stdout: Data(base.utf8), stderr: Data(), exitCode: 0) }
                    let extra =
                        "emulator-5556 device model:Wrong_One\nemulator-5558 device model:Target_AVD\n"
                    return OhmCommandOutput(stdout: Data((base + extra).utf8), stderr: Data(), exitCode: 0)
                }
                if args == ["-list-avds"] {
                    return OhmCommandOutput(stdout: Data("Target_AVD\n".utf8), stderr: Data(), exitCode: 0)
                }
                if args == ["-s", "emulator-5556", "emu", "avd", "name"] {
                    return OhmCommandOutput(stdout: Data("Wrong_One\nOK\n".utf8), stderr: Data(), exitCode: 0)
                }
                if args == ["-s", "emulator-5558", "emu", "avd", "name"] {
                    return OhmCommandOutput(stdout: Data("Target_AVD\nOK\n".utf8), stderr: Data(), exitCode: 0)
                }
                if args == ["-s", "emulator-5558", "shell", "getprop", "sys.boot_completed"] {
                    return OhmCommandOutput(stdout: Data("1\n".utf8), stderr: Data(), exitCode: 0)
                }
                return OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 1)
            },
            fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") })

        let opened = try await controller.openDevice(id: "avd:Target_AVD", owner: "dock")
        #expect(opened.device.id == "emulator-5558")
        #expect(opened.bootedByOhm == true)
    }

    // MARK: - Actions - Live Smoke Check

    @Test("Live simctl list smoke check when Xcode is installed")
    func liveSimctlSmoke() async {
        let controller = OhmDeviceController(runDirectoryURL: tempDir())
        let report = await controller.listDevices(forceRefresh: true, includePhysical: false)
        if report.xcodeAvailable {
            #expect(report.devices.contains { $0.platform.isAppleSimulator })
        }
    }

    // MARK: - Actions - Tool & CLI Wiring

    @Test("Dispatches device_list, schedule_task CRUD, and routes ohm device/schedule subcommands")
    func toolAndCLIWiring() async throws {
        let dir = tempDir()
        let deviceController = OhmDeviceController(
            runDirectoryURL: dir,
            commandRunner: { _, _, _ in OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 1) },
            fileExists: { _ in false })
        let taskStore = OhmScheduledTaskStore(storeURL: dir.appendingPathComponent("tasks.json"))
        let dispatcher = AgentToolDispatcher(
            artifactsDirectory: dir, deviceController: deviceController, scheduledTaskStore: taskStore)

        let devList = await dispatcher.dispatch(AgentToolCall(id: "d1", name: "device_list", argumentsJSON: "{}"))
        #expect(devList.isError == false)
        #expect(devList.contentJSON.contains("\"devices\""))

        let created = await dispatcher.dispatch(
            AgentToolCall(
                id: "s1", name: "schedule_task",
                argumentsJSON:
                    #"{"action":"create","title":"Check","prompt":"ping","scheduleType":"interval","everySeconds":60}"#
            ))
        #expect(created.isError == false)
        let listed = await dispatcher.dispatch(
            AgentToolCall(id: "s2", name: "schedule_task", argumentsJSON: #"{"action":"list"}"#))
        #expect(listed.contentJSON.contains("Check"))

        let lookContext = AgentPolicyContext(trustDialMode: .look)
        let blockedAct = await dispatcher.dispatch(
            AgentToolCall(
                id: "d2", name: "device_act",
                argumentsJSON: #"{"deviceId":"X","action":"tap","x":0.5,"y":0.5}"#),
            context: lookContext)
        #expect(blockedAct.isError == true)

        #expect(OhmCLIArgParser.routeTopLevel(["device", "list"]) == .subcommand("device", ["list"]))
        #expect(OhmCLIArgParser.routeTopLevel(["schedule", "list"]) == .subcommand("schedule", ["list"]))
    }

    // MARK: - Actions - Helpers

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-device-tests-\(UUID().uuidString)", isDirectory: true)
    }
}

private actor CommandTracker {
    var commands: [[String]] = []
    func record(_ command: [String]) { commands.append(command) }
}

private final class TestClock: @unchecked Sendable {
    var current = Date(timeIntervalSince1970: 1_700_000_000)
    func advance(by seconds: TimeInterval) { current = current.addingTimeInterval(seconds) }
}

private actor TestCounter {
    private var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}
