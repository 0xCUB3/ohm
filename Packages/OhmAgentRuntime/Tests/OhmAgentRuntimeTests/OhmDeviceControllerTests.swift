import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Synchronization
import Testing

@testable import OhmAgentRuntime

// `Darwin.flock` resolves to `struct flock` in Swift; bind libc `flock(2)` directly.
@_silgen_name("flock")
private func testFlock(_ fd: Int32, _ operation: Int32) -> Int32

@Suite("OhmDeviceController")
struct OhmDeviceControllerTests {
    // MARK: - Helpers

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-device-tests-\(UUID().uuidString)", isDirectory: true)
    }

    private func output(_ text: String = "", exitCode: Int32 = 0) -> OhmCommandOutput {
        OhmCommandOutput(stdout: Data(text.utf8), stderr: Data(), exitCode: exitCode)
    }

    private func makeController(
        dir: URL? = nil,
        idleTimeoutSeconds: TimeInterval = 600,
        fileExists: @escaping @Sendable (String) -> Bool = { _ in false },
        now: (@Sendable () -> Date)? = nil,
        isProcessAlive: (@Sendable (pid_t) -> Bool)? = nil,
        currentPID: pid_t = getpid(),
        runner: @escaping @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { _, _, _ in
            OhmCommandOutput(stdout: Data(), stderr: Data(), exitCode: 0)
        }
    ) -> OhmDeviceController {
        OhmDeviceController(
            runDirectoryURL: dir ?? tempDir(),
            idleTimeoutSeconds: idleTimeoutSeconds,
            commandRunner: runner,
            fileExists: fileExists,
            now: now ?? { Date() },
            isProcessAlive: isProcessAlive ?? { _ in false },
            currentPID: currentPID)
    }

    private func makeAdbController(
        tracker: CommandTracker,
        extra: @escaping @Sendable ([String]) -> OhmCommandOutput? = { _ in nil }
    ) -> OhmDeviceController {
        makeController(
            fileExists: { $0.hasSuffix("/adb") },
            runner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args == ["devices", "-l"] {
                    return self.output("List of devices attached\nemulator-5554 device model:Pixel_8\n")
                }
                return extra(args) ?? self.output()
            })
    }

    // MARK: - Actions - Parsing

    @Test("Parses simctl JSON across Apple simulator platforms and skips unavailable entries")
    func parsesSimctlJSON() {
        let json = """
            {"devices":{
              "com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
                {"udid":"AAA-111","name":"iPhone 16 Pro","state":"Booted","isAvailable":true,"deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro"},
                {"udid":"AAA-222","name":"Old iPhone","state":"Shutdown","isAvailable":false}
              ],
              "com.apple.CoreSimulator.SimRuntime.watchOS-11-2":[{"udid":"BBB-111","name":"Apple Watch","state":"Shutdown","isAvailable":true}],
              "com.apple.CoreSimulator.SimRuntime.tvOS-18-2":[{"udid":"CCC-111","name":"Apple TV","state":"Shutdown","isAvailable":true}],
              "com.apple.CoreSimulator.SimRuntime.xrOS-2-2":[{"udid":"DDD-111","name":"Vision Pro","state":"Shutdown","isAvailable":true}]
            }}
            """
        let devices = OhmDeviceController.parseSimctlDevices(Data(json.utf8))
        #expect(devices.count == 4 && !devices.contains { $0.udid == "AAA-222" })
        for (udid, platform) in [
            ("AAA-111", OhmSimulatedPlatform.ios), ("BBB-111", .watchOS), ("CCC-111", .tvOS), ("DDD-111", .visionOS),
        ] {
            #expect(devices.first { $0.udid == udid }?.platform == platform)
        }
        let ios = devices.first { $0.udid == "AAA-111" }
        #expect(ios?.isBooted == true && ios?.osVersion == "18.2")
    }

    @Test("Parses devicectl JSON supporting both modern properties and legacy keys")
    func parsesDevicectlJSON() {
        let json = """
            {"result":{"devices":[
              {"identifier":"UUID-1","properties":{
                "hardware":{"reality":"physical","marketingName":"iPhone 17 Pro","udid":"0000-PHYS"},
                "software":{"osVersionNumber":"27.4"},
                "state":{"name":"Alex Phone","bootState":"booted"},
                "connection":{"pairingState":"paired"}
              }},
              {"identifier":"UUID-2",
                "hardwareProperties":{"reality":"physical","productType":"iPhone16,1","udid":"0000-LEG"},
                "deviceProperties":{"name":"Legacy Phone","osVersionNumber":"18.0","bootState":"shutdown"},
                "connectionProperties":{"pairingState":"paired"}
              },
              {"identifier":"UUID-3","properties":{"hardware":{"reality":"simulated","udid":"SIM-IGNORE"}}}
            ]}}
            """
        let devices = OhmDeviceController.parseDevicectlDevices(Data(json.utf8))
        #expect(devices.count == 2)
        #expect(devices[0].id == "0000-PHYS" && devices[0].platform == .iosPhysical)
        #expect(devices[0].state == .connected && devices[0].osVersion == "27.4")
        #expect(devices[1].id == "0000-LEG" && devices[1].state == .available)
    }

    @Test("Parses adb devices and emulator AVDs and handles missing Android SDK gracefully")
    func parsesAndroidDiscovery() async {
        let running = OhmDeviceController.parseAdbDevices(
            """
            List of devices attached
            emulator-5554          device product:sdk_gphone model:Pixel_8_Pro device:emu64a transport_id:1
            R58N12345              offline transport_id:2
            """)
        #expect(running.count == 2)
        #expect(running[0].id == "emulator-5554" && running[0].name == "Pixel 8 Pro")
        #expect(running[0].isBooted && !running[0].isPhysical)
        #expect(running[1].state == .disconnected && running[1].isPhysical)

        let avds = OhmDeviceController.parseEmulatorAVDs(
            "INFO    | Checking\nPixel_8_Pro\nMedium_Phone\n", excluding: ["Pixel_8_Pro"])
        #expect(avds.count == 1 && avds[0].id == "avd:Medium_Phone" && avds[0].state == .shutdown)

        let missing = OhmDeviceController.resolveAndroidToolchain(
            candidateRoots: ["/nonexistent/sdk"], pathEnv: "", fileExists: { _ in false })
        #expect(!missing.isAvailable)

        let controller = makeController(runner: { _, _, _ in self.output(exitCode: 1) })
        let report = await controller.listDevices(forceRefresh: true, includePhysical: false)
        #expect(!report.androidAvailable && !report.xcodeAvailable && report.devices.isEmpty)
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
        #expect(!snap1.isDiff && snap1.elements.count == 5)
        #expect(snap1.text.contains("e3 button \"Sign In\" (100,500 880x120)"))
        #expect(snap1.element(ref: "e3")?.center == CGPoint(x: 540, y: 560))
        #expect(snap1.element(ref: "e5")?.value == "checked")

        let snap2 = bridge.parseAndroidHierarchy(
            firstXML.replacingOccurrences(of: "Sign In", with: "Continue"), deviceID: "emulator-5554")
        #expect(snap2.isDiff && snap2.unchangedCount == 4)
        #expect(snap2.text.contains("~ e3 button \"Continue\"") && !snap2.text.contains("Welcome"))

        let interactive = bridge.parseAndroidHierarchy(
            firstXML, deviceID: "emu-interactive", interactiveOnly: true)
        #expect(interactive.elements.count == 3 && interactive.elements.allSatisfy(\.isInteractive))
    }

    @Test("Enforces 32-entry adaptive depth cache cap")
    func depthCacheCap() {
        var bridge = OhmDeviceAXBridge()
        for idx in 0..<40 { bridge.recordDepth(for: "dev-\(idx)", requestedCap: 20, truncated: idx == 39) }
        #expect(bridge.cachedDepthEntriesCount() == OhmDeviceAXBridge.depthCacheLimit)
        #expect(bridge.effectiveDepthCap(for: "dev-39", requested: nil) == 18)
        #expect(bridge.effectiveDepthCap(for: "dev-0", requested: nil) == OhmDeviceAXBridge.defaultMaxDepth)
    }

    // MARK: - Actions - Ref Resolution & Acting

    @Test("Resolves snapshot refs to center coordinates for Android act calls")
    func refResolutionInAct() async throws {
        let tracker = CommandTracker()
        let xml = """
            <?xml version='1.0' encoding='UTF-8' ?>
            <hierarchy rotation="0"><node text="Submit" class="android.widget.Button" clickable="true" bounds="[180,620][380,668]" /></hierarchy>
            """
        let controller = makeAdbController(tracker: tracker) { args in
            args.contains("uiautomator") ? self.output(xml) : nil
        }
        _ = try await controller.snapshot(deviceID: "emulator-5554")
        let result = try await controller.act(deviceID: "emulator-5554", action: .tap(ref: "e1"))
        #expect(result.ok && result.resolvedPoint == CGPoint(x: 280, y: 644))
        #expect(await tracker.commands.contains { $0.suffix(4) == ["input", "tap", "280", "644"] })
    }

    // MARK: - Actions - Locking & Idle Leases

    @Test("Reclaims stale PID lock files and rejects contention from live processes")
    func lockContentionAndStaleReclaim() async throws {
        let dir = tempDir()
        let devID = "TEST-UDID-LOCK"
        let controller = makeController(dir: dir, isProcessAlive: { $0 == 9999 }, currentPID: 1001)
        let lockURL = await controller.lockFileURL(for: devID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        try Data(#"{"pid":9999,"owner":"other","acquiredAt":0}"#.utf8).write(to: lockURL)
        await #expect(throws: OhmDeviceError.deviceLocked(deviceID: devID, ownerPID: 9999, lockPath: lockURL.path)) {
            try await controller.acquireLock(for: devID, owner: "agent-a")
        }

        try Data(#"{"pid":4242,"owner":"crashed","acquiredAt":0}"#.utf8).write(to: lockURL)
        #expect(try await controller.acquireLock(for: devID, owner: "agent-a") == lockURL.path)
        await controller.releaseLock(for: devID)
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test("Idle auto-shutdown stops Ohm-booted devices and leaves user-booted devices running")
    func idleLeaseAutoShutdown() async throws {
        let tracker = CommandTracker()
        let clock = TestClock()
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"OWNED-1","name":"Owned Sim","state":"Shutdown","isAvailable":true},
              {"udid":"USER-1","name":"User Sim","state":"Booted","isAvailable":true}
            ]}}
            """
        let controller = makeController(
            idleTimeoutSeconds: 600, now: { clock.current },
            runner: { exe, args, _ in
                await tracker.record([exe] + args)
                return args.contains("list") ? self.output(simJSON) : self.output()
            })

        let owned = try await controller.openDevice(id: "OWNED-1", owner: "chat-1")
        let user = try await controller.openDevice(id: "USER-1", owner: "chat-2")
        #expect(owned.bootedByOhm && !owned.wasAlreadyBooted && !user.bootedByOhm && user.wasAlreadyBooted)

        await controller.releaseLease(deviceID: "OWNED-1", owner: "chat-1")
        await controller.releaseLease(deviceID: "USER-1", owner: "chat-2")

        clock.advance(by: 300)
        await controller.reapIdleDevices()
        #expect(await !tracker.commands.contains { $0.contains("shutdown") })

        clock.advance(by: 301)
        await controller.reapIdleDevices()
        let afterReap = await tracker.commands
        #expect(afterReap.contains { $0.contains("shutdown") && $0.contains("OWNED-1") })
        #expect(!afterReap.contains { $0.contains("shutdown") && $0.contains("USER-1") })

        #expect(await !controller.hasActiveLease(for: "USER-1"))
        try await controller.closeDevice(id: "USER-1", owner: "chat-2", forceShutdown: true)
        #expect(await !tracker.commands.contains { $0.contains("shutdown") && $0.contains("USER-1") })
    }

    @Test("Shared controller enforces same-PID cross-owner lease exclusivity and re-entrant same-owner locks")
    func sharedLeaseExclusivity() async throws {
        let devID = "SHARED-LOCK-DEV"
        let controller = makeController(isProcessAlive: { _ in true }, currentPID: getpid())
        let lockURL = await controller.lockFileURL(for: devID)

        #expect(try await controller.acquireLock(for: devID, owner: "dock") == lockURL.path)
        #expect(try await controller.acquireLock(for: devID, owner: "dock") == lockURL.path)
        await #expect(
            throws: OhmDeviceError.deviceLocked(deviceID: devID, ownerPID: getpid(), lockPath: lockURL.path)
        ) {
            try await controller.acquireLock(for: devID, owner: "agent-chat")
        }
        await controller.releaseLock(for: devID, owner: "agent-chat")
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
        await controller.releaseLock(for: devID, owner: "dock")
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))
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
            OhmDeviceController.resolveNormalizedPoint(x: nil, y: nil, xNorm: 1.5, yNorm: -0.2, screenSize: nil)
                == CGPoint(x: 1, y: 0))

        let tracker = CommandTracker()
        let controller = makeAdbController(tracker: tracker) { args in
            args.suffix(2) == ["wm", "size"] ? self.output("Physical size: 1000x2000\n") : nil
        }
        _ = try await controller.act(deviceID: "emulator-5554", action: .tap(xNorm: 0.5, yNorm: 0.25))
        _ = try await controller.act(
            deviceID: "emulator-5554",
            action: .swipe(durationMs: 250, xNorm: 0.1, yNorm: 0.8, endXNorm: 0.9, endYNorm: 0.2))
        let cmds = await tracker.commands
        #expect(cmds.filter { $0.suffix(2) == ["devices", "-l"] }.count == 1)
        #expect(cmds.filter { $0.suffix(2) == ["wm", "size"] }.count == 1)
        #expect(cmds.contains { $0.suffix(4) == ["input", "tap", "500", "500"] })
        #expect(cmds.contains { $0.suffix(7) == ["input", "swipe", "100", "1599", "899", "400", "250"] })
    }

    @Test("Escapes Android shell arguments, maps logical keys, and validates packages")
    func androidShellEscapingAndKeys() async throws {
        #expect(OhmDeviceController.androidShellQuote("a&b 'c'") == "'a&b '\\''c'\\'''")
        #expect(OhmDeviceController.androidInputTextArgument("hi there & 'ok'") == "'hi%sthere%s&%s'\\''ok'\\'''")
        for (input, expected) in [
            ("return", "KEYCODE_ENTER"), ("backspace", "KEYCODE_DEL"), ("escape", "KEYCODE_ESCAPE"),
            ("up", "KEYCODE_DPAD_UP"), ("space", "KEYCODE_SPACE"), ("home", "KEYCODE_HOME"),
            ("lock", "KEYCODE_POWER"), ("KEYCODE_ENTER; rm -rf /", nil),
        ] as [(String, String?)] {
            #expect(OhmDeviceController.resolveAndroidKeycode(input) == expected, "\(input)")
        }
        #expect(OhmDeviceController.validateAndroidPackageName("com.example.app"))
        #expect(!OhmDeviceController.validateAndroidPackageName("com.example; id"))

        let tracker = CommandTracker()
        let controller = makeAdbController(tracker: tracker)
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
        let adbOut = "List of devices attached\nemulator-5554 device model:Pixel_8\nR58N12345 device model:Galaxy_S24\n"
        let dcJSON = """
            {"result":{"devices":[{"identifier":"UUID-1","properties":{
              "hardware":{"reality":"physical","marketingName":"iPhone 17","udid":"PHYS-IOS"},
              "software":{"osVersionNumber":"27.0"},
              "state":{"name":"Alex Phone","bootState":"booted"},
              "connection":{"pairingState":"paired"}
            }}]}}
            """
        let controller = makeController(
            fileExists: { $0.hasSuffix("/adb") },
            runner: { _, args, _ in
                if args.contains("devicectl"), let idx = args.firstIndex(of: "--json-output"), idx + 1 < args.count {
                    try? Data(dcJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                    return self.output()
                }
                return args == ["devices", "-l"] ? self.output(adbOut) : self.output(exitCode: 1)
            })

        let withPhysical = await controller.listDevices(forceRefresh: true, includePhysical: true)
        #expect(Set(["PHYS-IOS", "R58N12345", "emulator-5554"]).isSubset(of: withPhysical.devices.map(\.id)))

        let simOnly = await controller.listDevices(forceRefresh: false, includePhysical: false)
        let simIDs = Set(simOnly.devices.map(\.id))
        #expect(!simIDs.contains("PHYS-IOS") && !simIDs.contains("R58N12345") && simIDs.contains("emulator-5554"))

        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "PHYS-IOS", action: .tap(xNorm: 0.5, yNorm: 0.5))
        }
        await #expect(throws: OhmDeviceError.self) { try await controller.snapshot(deviceID: "PHYS-IOS") }
    }

    @Test("Matches newly booted Android AVD by exact serial and emu avd name")
    func androidBootMatchesExactAVD() async throws {
        #expect(OhmDeviceController.parseAdbAVDName("Pixel_8_Pro\r\nOK\r\n") == "Pixel_8_Pro")
        let pollCounter = TestCounter()
        let controller = makeController(
            fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
            runner: { _, args, _ in
                if args == ["devices", "-l"] {
                    let count = await pollCounter.next()
                    let base = "List of devices attached\nemulator-5554 device model:Other_AVD\n"
                    let extra =
                        count <= 2
                        ? "" : "emulator-5556 device model:Wrong_One\nemulator-5558 device model:Target_AVD\n"
                    return self.output(base + extra)
                }
                switch args {
                case ["-list-avds"]: return self.output("Target_AVD\n")
                case ["-s", "emulator-5556", "emu", "avd", "name"]: return self.output("Wrong_One\nOK\n")
                case ["-s", "emulator-5558", "emu", "avd", "name"]: return self.output("Target_AVD\nOK\n")
                case ["-s", "emulator-5558", "shell", "getprop", "sys.boot_completed"]: return self.output("1\n")
                default: return self.output(exitCode: 1)
                }
            })
        let opened = try await controller.openDevice(id: "avd:Target_AVD", owner: "dock")
        #expect(opened.device.id == "emulator-5558" && opened.bootedByOhm)
    }

    // MARK: - Actions - Astra P1 Regression Coverage

    @Test("Allows Dock viewer attachment alongside Ask default lease without contention or premature shutdown")
    func askAndDockViewerHarmony() async throws {
        let tracker = CommandTracker()
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"SIM-HARMONY","name":"iPhone 16","state":"Shutdown","isAvailable":true}
            ]}}
            """
        let controller = makeController(
            runner: { exe, args, _ in
                await tracker.record([exe] + args)
                return args.contains("list") ? self.output(simJSON) : self.output()
            })

        let askOpen = try await controller.openDevice(id: "SIM-HARMONY", owner: "default")
        #expect(askOpen.bootedByOhm && askOpen.leaseOwner == "default")

        let dockAttach = try await controller.openOrAttach(
            id: "SIM-HARMONY", owner: "orbit-device-dock", asViewer: true)
        #expect(dockAttach.device.id == "SIM-HARMONY" && dockAttach.leaseOwner == "orbit-device-dock")

        // Dock detaching or attempting force shutdown must leave Ask's primary lease and device alive.
        try await controller.closeDevice(id: "SIM-HARMONY", owner: "orbit-device-dock", forceShutdown: true)
        #expect(await controller.hasActiveLease(for: "SIM-HARMONY"))
        #expect(await !tracker.commands.contains { $0.contains("shutdown") && $0.contains("SIM-HARMONY") })

        // Re-attaching and calling detachViewer also preserves Ask's lease.
        _ = try await controller.openOrAttach(id: "SIM-HARMONY", owner: "orbit-device-dock", asViewer: true)
        await controller.detachViewer(id: "SIM-HARMONY", viewerOwner: "orbit-device-dock")
        #expect(await controller.hasActiveLease(for: "SIM-HARMONY"))
        #expect(await !tracker.commands.contains { $0.contains("shutdown") && $0.contains("SIM-HARMONY") })

        // Closing by the primary owner shuts down the Ohm-booted device.
        try await controller.closeDevice(id: "SIM-HARMONY", owner: "default", forceShutdown: true)
        #expect(await tracker.commands.contains { $0.contains("shutdown") && $0.contains("SIM-HARMONY") })
        #expect(await !controller.hasActiveLease(for: "SIM-HARMONY"))

        // When unleased, openOrAttach(..., asViewer: true) opens and leases normally for the Dock.
        let unleased = try await controller.openOrAttach(
            id: "SIM-HARMONY", owner: "orbit-device-dock", asViewer: true)
        #expect(unleased.leaseOwner == "orbit-device-dock")
        #expect(await controller.hasActiveLease(for: "SIM-HARMONY"))
    }

    @Test("Enforces lease ownership on act and forceShutdown and holds flock during idle shutdown")
    func leaseEnforcementAndIdleShutdownFlock() async throws {
        let dir = tempDir()
        let clock = TestClock()
        let tracker = CommandTracker()
        let lockProbe = LockProbe()
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"LOCKED-SIM","name":"iPhone 16","state":"Shutdown","isAvailable":true}
            ]}}
            """
        let controller = makeController(
            dir: dir, idleTimeoutSeconds: 60, now: { clock.current },
            runner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args.contains("shutdown") {
                    let lockPath = dir.appendingPathComponent("device-LOCKED-SIM.lock").path
                    let fd = Darwin.open(lockPath, O_RDWR)
                    let couldLock = fd >= 0 && testFlock(fd, LOCK_EX | LOCK_NB) == 0
                    if fd >= 0 {
                        if couldLock { _ = testFlock(fd, LOCK_UN) }
                        Darwin.close(fd)
                    }
                    await lockProbe.record(fileExists: fd >= 0, lockAcquiredDuringShutdown: couldLock)
                }
                return args.contains("list") ? self.output(simJSON) : self.output()
            })

        _ = try await controller.openDevice(id: "LOCKED-SIM", owner: "agent-a")
        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "LOCKED-SIM", action: .tap(xNorm: 0.5, yNorm: 0.5), owner: "agent-b")
        }
        try await controller.closeDevice(id: "LOCKED-SIM", owner: "agent-b", forceShutdown: true)
        #expect(await !tracker.commands.contains { $0.contains("shutdown") })
        #expect(await controller.hasActiveLease(for: "LOCKED-SIM"))

        await controller.releaseLease(deviceID: "LOCKED-SIM", owner: "agent-a")
        clock.advance(by: 61)
        await controller.reapIdleDevices()

        let probe = await lockProbe.result
        #expect(probe.fileExists)
        #expect(!probe.lockAcquiredDuringShutdown)
        let lockURL = await controller.lockFileURL(for: "LOCKED-SIM")
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test("Rejects openDevice for physical Apple devices consistently")
    func rejectsPhysicalAppleOpenDevice() async throws {
        let dcJSON = """
            {"result":{"devices":[{"identifier":"UUID-1","properties":{
              "hardware":{"reality":"physical","marketingName":"iPhone 17","udid":"PHYS-APPLE-1"},
              "software":{"osVersionNumber":"27.0"},
              "state":{"name":"Alex Phone","bootState":"booted"},
              "connection":{"pairingState":"paired"}
            }}]}}
            """
        let controller = makeController(runner: { _, args, _ in
            if args.contains("devicectl"), let idx = args.firstIndex(of: "--json-output"), idx + 1 < args.count {
                try? Data(dcJSON.utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return self.output()
            }
            return self.output(exitCode: 1)
        })

        await #expect(throws: OhmDeviceError.self) {
            try await controller.openDevice(id: "PHYS-APPLE-1", owner: "default")
        }
        #expect(await !controller.hasActiveLease(for: "PHYS-APPLE-1"))
        await #expect(throws: OhmDeviceError.self) {
            try await controller.openOrAttach(id: "PHYS-APPLE-1", owner: "orbit-device-dock", asViewer: true)
        }
    }

    @Test("Guards non-finite and oversized coordinates and durations without trapping")
    func numericConversionGuards() async throws {
        #expect(OhmDeviceController.clampUnit(.nan) == 0)
        #expect(OhmDeviceController.clampUnit(.infinity) == 0)
        #expect(OhmDeviceController.clampUnit(-.infinity) == 0)
        #expect(OhmDeviceController.clampDurationMs(Int.max) == OhmDeviceController.maxDurationMs)
        #expect(OhmDeviceController.clampDurationMs(-500) == 0)
        #expect(OhmDeviceController.clampDurationMs(.nan) == 0)
        #expect(OhmDeviceController.clampDurationMs(.infinity) == 0)
        #expect(OhmDeviceController.clampPixelCoordinate(.nan, maxExtent: 1000) == 0)
        #expect(OhmDeviceController.clampPixelCoordinate(1e20, maxExtent: 999) == 999)
        #expect(OhmDeviceController.clampPixelCoordinate(-1e20, maxExtent: 999) == 0)
        #expect(
            OhmDeviceController.resolveNormalizedPoint(x: .nan, y: 0.5, xNorm: nil, yNorm: nil, screenSize: nil) == nil)
        #expect(
            OhmDeviceController.resolveNormalizedPoint(
                x: nil, y: nil, xNorm: .infinity, yNorm: 0.5, screenSize: CGSize(width: 1000, height: 2000)) == nil)
        #expect(
            OhmDeviceController.resolvePixelPoint(
                x: .infinity, y: .nan, xNorm: nil, yNorm: nil, screenSize: CGSize(width: 1000, height: 2000)) == nil)

        let tracker = CommandTracker()
        let controller = makeAdbController(tracker: tracker) { args in
            args.suffix(2) == ["wm", "size"] ? self.output("Physical size: 1000x2000\n") : nil
        }
        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "emulator-5554", action: .tap(x: .nan, y: .infinity))
        }
        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "emulator-5554", action: .tap(xNorm: .infinity, yNorm: 0.5))
        }
        _ = try await controller.act(deviceID: "emulator-5554", action: .tap(xNorm: 0.5, yNorm: 0.5))
        _ = try await controller.act(
            deviceID: "emulator-5554", action: .longPress(x: 1e20, y: 1e20, durationMs: Int.max))
        _ = try await controller.act(
            deviceID: "emulator-5554",
            action: .swipe(x1: -1e20, y1: 0, x2: 1e20, y2: 1e20, durationMs: -100))
        let cmds = await tracker.commands
        #expect(cmds.contains { $0.suffix(7) == ["input", "swipe", "999", "1999", "999", "1999", "60000"] })
        #expect(cmds.contains { $0.suffix(7) == ["input", "swipe", "0", "0", "999", "1999", "0"] })
    }

    // MARK: - Actions - Opus Blocker #1, Idle Timer & W7-Verify Fixes

    @Test("Provides LocalizedError descriptions for all OhmDeviceError cases")
    func localizedErrorDescriptions() {
        let cases: [OhmDeviceError] = [
            .deviceNotFound("D1"), .toolchainUnavailable("no adb"), .bootTimedOut("D1"),
            .deviceLocked(deviceID: "D1", ownerPID: 42, lockPath: "/tmp/d1.lock"),
            .commandFailed(command: "simctl", exitCode: 1, stderr: "boom"),
            .refNotFound(ref: "e1", deviceID: "D1"), .missingTargetCoordinates("tap"),
            .unsupportedAction(action: "rotate", platform: .ios, reason: "missing"),
        ]
        for err in cases {
            #expect(err.errorDescription == err.description)
            #expect(!(err.errorDescription ?? "").isEmpty)
        }
    }

    @Test("Hands off sole Dock lease to agent, allows viewer actions, and posts didActNotification")
    func dockHandoffViewerActAndNotification() async throws {
        let tracker = CommandTracker()
        let adbOut = "List of devices attached\nemulator-5554 device model:Pixel_8\n"
        let controller = makeController(
            fileExists: { $0.hasSuffix("/adb") },
            runner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args == ["devices", "-l"] { return self.output(adbOut) }
                if args.suffix(2) == ["wm", "size"] { return self.output("Physical size: 1000x2000\n") }
                return self.output()
            })

        let dockOpen = try await controller.openOrAttach(
            id: "emulator-5554", owner: OhmDeviceController.dockViewerOwner, asViewer: true)
        #expect(dockOpen.leaseOwner == OhmDeviceController.dockViewerOwner)

        let agentOpen = try await controller.openDevice(id: "emulator-5554", owner: "thread:AGENT-1")
        #expect(agentOpen.leaseOwner == "thread:AGENT-1")

        let acted = TestIDs()
        let token = NotificationCenter.default.addObserver(
            forName: OhmDeviceController.didActNotification, object: nil, queue: nil
        ) { note in
            if let id = note.object as? String { acted.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let dockAct = try await controller.act(
            deviceID: "emulator-5554", action: .tap(xNorm: 0.5, yNorm: 0.5),
            owner: OhmDeviceController.dockViewerOwner)
        let agentAct = try await controller.act(
            deviceID: "emulator-5554", action: .tap(xNorm: 0.2, yNorm: 0.2), owner: "thread:AGENT-1")
        #expect(dockAct.ok && agentAct.ok)
        #expect(acted.values == ["emulator-5554", "emulator-5554"])

        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(
                deviceID: "emulator-5554", action: .tap(xNorm: 0.1, yNorm: 0.1), owner: "thread:OTHER")
        }

        try await controller.closeDevice(
            id: "emulator-5554", owner: OhmDeviceController.dockViewerOwner, forceShutdown: true)
        #expect(await controller.hasActiveLease(for: "emulator-5554"))
    }

    @Test("Idle shutdown timer runs shutdown command without self-cancellation")
    func idleTimerDoesNotSelfCancel() async throws {
        let probe = CancellationProbe()
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"TIMER-SIM","name":"Timer Sim","state":"Shutdown","isAvailable":true}
            ]}}
            """
        let controller = makeController(
            idleTimeoutSeconds: 0.05,
            runner: { _, args, _ in
                if args.contains("shutdown") && args.contains("TIMER-SIM") {
                    await probe.record(cancelled: Task.isCancelled)
                }
                return args.contains("list") ? self.output(simJSON) : self.output()
            })

        _ = try await controller.openDevice(id: "TIMER-SIM", owner: "agent-t")
        await controller.releaseLease(deviceID: "TIMER-SIM", owner: "agent-t")

        var sawShutdown = false
        for _ in 0..<40 {
            if await probe.shutdownCalled {
                sawShutdown = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(sawShutdown)
        #expect(await !probe.wasCancelled)
    }

    @Test("Simulator screenshot writes to unique temp file, never '-', honors format, and cleans up")
    func simulatorScreenshotUsesTempFile() async throws {
        let tracker = CommandTracker()
        let pngData = makeTestImageData(type: "public.png")
        let jpegData = makeTestImageData(type: "public.jpeg")
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"SHOT-SIM","name":"Shot Sim","state":"Booted","isAvailable":true}
            ]}}
            """
        let controller = makeController(runner: { exe, args, _ in
            await tracker.record([exe] + args)
            if args.contains("list") { return self.output(simJSON) }
            if args.contains("screenshot"), let outPath = args.last {
                let bytes = args.contains("--type=jpeg") ? jpegData : pngData
                try bytes.write(to: URL(fileURLWithPath: outPath))
            }
            return self.output()
        })

        let pngShot = try await controller.screenshot(deviceID: "SHOT-SIM", format: .png)
        let jpegShot = try await controller.screenshot(deviceID: "SHOT-SIM", format: .jpeg)
        #expect(pngShot.format == .png && pngShot.mimeType == "image/png" && !pngShot.data.isEmpty)
        #expect(jpegShot.format == .jpeg && jpegShot.mimeType == "image/jpeg" && !jpegShot.data.isEmpty)

        let shotCommands = await tracker.commands.filter { $0.contains("screenshot") }
        #expect(shotCommands.count == 2)
        for cmd in shotCommands {
            #expect(!cmd.contains("-"))
            let outPath = try #require(cmd.last)
            #expect(outPath.contains("ohm-simshot-"))
            #expect(!FileManager.default.fileExists(atPath: outPath))
        }
        #expect(shotCommands[0].contains("--type=png") && shotCommands[1].contains("--type=jpeg"))
    }

    @Test("Cross-process closeDevice shuts down persisted bootedByOhm lockfile and rejects live flock")
    func crossProcessClosePersistedLock() async throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tracker = CommandTracker()
        let lockProbe = LockProbe()
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"CLI-SIM","name":"CLI Sim","state":"Booted","isAvailable":true},
              {"udid":"USER-CLI-SIM","name":"User Sim","state":"Booted","isAvailable":true}
            ]}}
            """
        let controller = makeController(
            dir: dir, isProcessAlive: { $0 == 9999 }, currentPID: 2002,
            runner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args.contains("shutdown"), let id = args.last {
                    let lockPath = dir.appendingPathComponent("device-\(id).lock").path
                    let fd = Darwin.open(lockPath, O_RDWR)
                    let couldLock = fd >= 0 && testFlock(fd, LOCK_EX | LOCK_NB) == 0
                    if fd >= 0 {
                        if couldLock { _ = testFlock(fd, LOCK_UN) }
                        Darwin.close(fd)
                    }
                    await lockProbe.record(fileExists: fd >= 0, lockAcquiredDuringShutdown: couldLock)
                }
                return args.contains("list") ? self.output(simJSON) : self.output()
            })

        let liveURL = await controller.lockFileURL(for: "CLI-SIM")
        try Data(#"{"pid":9999,"owner":"ohm-app","acquiredAt":0,"bootedByOhm":true}"#.utf8).write(to: liveURL)
        let liveFD = Darwin.open(liveURL.path, O_RDWR)
        #expect(liveFD >= 0 && testFlock(liveFD, LOCK_EX | LOCK_NB) == 0)
        await #expect(
            throws: OhmDeviceError.deviceLocked(deviceID: "CLI-SIM", ownerPID: 9999, lockPath: liveURL.path)
        ) {
            try await controller.closeDevice(id: "CLI-SIM", owner: "cli", forceShutdown: true)
        }
        #expect(await !tracker.commands.contains { $0.contains("shutdown") })
        _ = testFlock(liveFD, LOCK_UN)
        Darwin.close(liveFD)

        // User-booted persisted lockfile must not shut down.
        let userURL = await controller.lockFileURL(for: "USER-CLI-SIM")
        try Data(#"{"pid":4242,"owner":"cli","acquiredAt":0,"bootedByOhm":false}"#.utf8).write(to: userURL)
        try await controller.closeDevice(id: "USER-CLI-SIM", owner: "cli", forceShutdown: true)
        #expect(await !tracker.commands.contains { $0.contains("shutdown") && $0.contains("USER-CLI-SIM") })

        // Exited owner with bootedByOhm: true must shut down while holding flock, then unlink lockfile.
        try Data(#"{"pid":4242,"owner":"cli","acquiredAt":0,"bootedByOhm":true}"#.utf8).write(to: liveURL)
        let didShutdown = try await controller.closeDevice(id: "CLI-SIM", owner: "cli", forceShutdown: true)
        #expect(didShutdown)
        #expect(await tracker.commands.contains { $0.contains("shutdown") && $0.contains("CLI-SIM") })
        let probe = await lockProbe.result
        #expect(probe.fileExists && !probe.lockAcquiredDuringShutdown)
        #expect(!FileManager.default.fileExists(atPath: liveURL.path))
    }

    @Test("Separate-controller open -> act -> close and open -> open -> close preserve bootedByOhm and shut down")
    func separateControllerFlowsPreserveBootedByOhm() async throws {
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"FLOW-SIM","name":"Flow Sim","state":"Shutdown","isAvailable":true}
            ]}}
            """
        let bootedJSON = simJSON.replacingOccurrences(of: "Shutdown", with: "Booted")

        // Flow 1: open -> act -> close --shutdown
        do {
            let dir = tempDir()
            let tracker = CommandTracker()
            let isBooted = TestFlag()
            let runner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { exe, args, _ in
                await tracker.record([exe] + args)
                if args.contains("boot") { isBooted.set(true) }
                if args.contains("shutdown") { isBooted.set(false) }
                if args.contains("list") { return self.output(isBooted.value ? bootedJSON : simJSON) }
                return self.output()
            }
            do {
                let c1 = makeController(dir: dir, isProcessAlive: { $0 == 101 }, currentPID: 101, runner: runner)
                let opened = try await c1.openDevice(id: "FLOW-SIM", owner: "cli")
                #expect(opened.bootedByOhm)
            }
            do {
                let c2 = makeController(dir: dir, isProcessAlive: { $0 == 102 }, currentPID: 102, runner: runner)
                let acted = try await c2.act(
                    deviceID: "FLOW-SIM", action: .openURL("https://example.com"), owner: "cli")
                #expect(acted.ok)
            }
            do {
                let c3 = makeController(dir: dir, isProcessAlive: { $0 == 103 }, currentPID: 103, runner: runner)
                let closed = try await c3.closeDevice(id: "FLOW-SIM", owner: "cli", forceShutdown: true)
                #expect(closed)
            }
            #expect(await tracker.commands.contains { $0.contains("shutdown") && $0.contains("FLOW-SIM") })
        }

        // Flow 2: open -> open -> close --shutdown
        do {
            let dir = tempDir()
            let tracker = CommandTracker()
            let isBooted = TestFlag()
            let runner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { exe, args, _ in
                await tracker.record([exe] + args)
                if args.contains("boot") { isBooted.set(true) }
                if args.contains("shutdown") { isBooted.set(false) }
                if args.contains("list") { return self.output(isBooted.value ? bootedJSON : simJSON) }
                return self.output()
            }
            do {
                let c1 = makeController(dir: dir, isProcessAlive: { $0 == 201 }, currentPID: 201, runner: runner)
                #expect(try await c1.openDevice(id: "FLOW-SIM", owner: "cli").bootedByOhm)
            }
            do {
                let c2 = makeController(dir: dir, isProcessAlive: { $0 == 202 }, currentPID: 202, runner: runner)
                let reopened = try await c2.openDevice(id: "FLOW-SIM", owner: "cli")
                #expect(reopened.wasAlreadyBooted && reopened.bootedByOhm)
            }
            do {
                let c3 = makeController(dir: dir, isProcessAlive: { $0 == 203 }, currentPID: 203, runner: runner)
                #expect(try await c3.closeDevice(id: "FLOW-SIM", owner: "cli", forceShutdown: true))
            }
            #expect(await tracker.commands.contains { $0.contains("shutdown") && $0.contains("FLOW-SIM") })
        }
    }

    @Test("Resolves device names and AVD aliases on close and returns false for unknown devices")
    func closeResolvesNamesAndAVDAliases() async throws {
        // Open & close by simulator name ("iPhone 16")
        do {
            let dir = tempDir()
            let tracker = CommandTracker()
            let isBooted = TestFlag()
            let shutdownJSON = """
                {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
                  {"udid":"NAME-SIM","name":"iPhone 16","state":"Shutdown","isAvailable":true}
                ]}}
                """
            let bootedJSON = shutdownJSON.replacingOccurrences(of: "Shutdown", with: "Booted")
            let runner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { exe, args, _ in
                await tracker.record([exe] + args)
                if args.contains("boot") { isBooted.set(true) }
                if args.contains("shutdown") { isBooted.set(false) }
                if args.contains("list") { return self.output(isBooted.value ? bootedJSON : shutdownJSON) }
                return self.output()
            }
            do {
                let c1 = makeController(dir: dir, isProcessAlive: { $0 == 301 }, currentPID: 301, runner: runner)
                let opened = try await c1.openDevice(id: "iPhone 16", owner: "cli")
                #expect(opened.device.id == "NAME-SIM" && opened.bootedByOhm)
            }
            do {
                let c2 = makeController(dir: dir, isProcessAlive: { $0 == 302 }, currentPID: 302, runner: runner)
                #expect(try await !c2.closeDevice(id: "Made Up Device", owner: "cli", forceShutdown: true))
                #expect(try await c2.closeDevice(id: "iPhone 16", owner: "cli", forceShutdown: true))
            }
            #expect(await tracker.commands.contains { $0.contains("shutdown") && $0.contains("NAME-SIM") })
        }

        // open avd:Pixel_Test -> close emulator-5554 and close Pixel_Test across processes
        for closeAlias in ["emulator-5554", "Pixel_Test"] {
            let dir = tempDir()
            let tracker = CommandTracker()
            let isBooted = TestFlag()
            let runner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { exe, args, _ in
                await tracker.record([exe] + args)
                if args == ["devices", "-l"] {
                    let body =
                        isBooted.value
                        ? "List of devices attached\nemulator-5554 device model:Pixel_Test\n"
                        : "List of devices attached\n"
                    return self.output(body)
                }
                if args == ["-list-avds"] { return self.output("Pixel_Test\n") }
                if args == ["-s", "emulator-5554", "emu", "avd", "name"] {
                    isBooted.set(true)
                    return self.output("Pixel_Test\nOK\n")
                }
                if args == ["-s", "emulator-5554", "shell", "getprop", "sys.boot_completed"] {
                    return self.output("1\n")
                }
                if args == ["-s", "emulator-5554", "emu", "kill"] {
                    isBooted.set(false)
                    return self.output()
                }
                return self.output(exitCode: 1)
            }
            do {
                let opened = try await OhmDeviceController(
                    runDirectoryURL: dir, commandRunner: runner,
                    detachedLauncher: { _, _ in isBooted.set(true) },
                    fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
                    isProcessAlive: { $0 == 401 }, currentPID: 401
                ).openDevice(id: "avd:Pixel_Test", owner: "cli")
                #expect(opened.device.id == "emulator-5554" && opened.bootedByOhm)
            }
            do {
                let c2 = makeController(
                    dir: dir,
                    fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
                    isProcessAlive: { $0 == 402 }, currentPID: 402, runner: runner)
                #expect(try await c2.closeDevice(id: closeAlias, owner: "cli", forceShutdown: true))
            }
            #expect(await tracker.commands.contains { $0.suffix(4) == ["-s", "emulator-5554", "emu", "kill"] })
        }
    }

    @Test("Android Dock handoff keeps canonical avd lockKey without leaking and updates canShutDown")
    func androidDockHandoffNoLockLeakAndCanShutDown() async throws {
        let dir = tempDir()
        let tracker = CommandTracker()
        let isBooted = TestFlag()
        let controller = OhmDeviceController(
            runDirectoryURL: dir,
            commandRunner: { exe, args, _ in
                await tracker.record([exe] + args)
                if args == ["devices", "-l"] {
                    let body =
                        isBooted.value
                        ? "List of devices attached\nemulator-5554 device model:Pixel_X\n"
                        : "List of devices attached\n"
                    return self.output(body)
                }
                if args == ["-list-avds"] { return self.output("Pixel_X\n") }
                if args == ["-s", "emulator-5554", "emu", "avd", "name"] { return self.output("Pixel_X\nOK\n") }
                if args == ["-s", "emulator-5554", "shell", "getprop", "sys.boot_completed"] {
                    return self.output("1\n")
                }
                if args == ["-s", "emulator-5554", "emu", "kill"] {
                    isBooted.set(false)
                    return self.output()
                }
                return self.output(exitCode: 1)
            },
            detachedLauncher: { _, _ in isBooted.set(true) },
            fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
            isProcessAlive: { _ in true }, currentPID: getpid())

        let dockOpen = try await controller.openOrAttach(
            id: "avd:Pixel_X", owner: OhmDeviceController.dockViewerOwner, asViewer: true)
        #expect(dockOpen.device.id == "emulator-5554" && dockOpen.bootedByOhm)
        #expect(await controller.canShutDown(deviceID: "emulator-5554", owner: OhmDeviceController.dockViewerOwner))

        let agentOpen = try await controller.openDevice(id: "emulator-5554", owner: "thread:AGENT-X")
        #expect(agentOpen.leaseOwner == "thread:AGENT-X" && agentOpen.bootedByOhm)
        #expect(await !controller.canShutDown(deviceID: "emulator-5554", owner: OhmDeviceController.dockViewerOwner))
        #expect(await !controller.canShutDown(deviceID: "avd:Pixel_X", owner: OhmDeviceController.dockViewerOwner))
        #expect(await controller.canShutDown(deviceID: "emulator-5554", owner: "thread:AGENT-X"))

        let didShutdown = try await controller.closeDevice(
            id: "emulator-5554", owner: "thread:AGENT-X", forceShutdown: true)
        #expect(didShutdown)
        #expect(await !controller.hasActiveLease(for: "emulator-5554"))

        // Dock cleanly reopens avd:Pixel_X with zero lock leak.
        let reopen = try await controller.openOrAttach(
            id: "avd:Pixel_X", owner: OhmDeviceController.dockViewerOwner, asViewer: true)
        #expect(reopen.device.id == "emulator-5554" && reopen.bootedByOhm)
        #expect(await controller.canShutDown(deviceID: "emulator-5554", owner: OhmDeviceController.dockViewerOwner))
    }

    @Test("AgentToolDispatcher derives per-thread device owner and ignores caller-supplied owner")
    func dispatcherUsesThreadOwner() async throws {
        let dir = tempDir()
        let threadID = UUID()
        let expectedOwner = "thread:\(threadID.uuidString)"
        let adbOut = "List of devices attached\nemulator-5554 device model:Pixel_8\n"
        let devices = makeController(
            dir: dir, fileExists: { $0.hasSuffix("/adb") },
            runner: { _, args, _ in
                if args == ["devices", "-l"] { return self.output(adbOut) }
                if args.suffix(2) == ["wm", "size"] { return self.output("Physical size: 1000x2000\n") }
                return self.output()
            })
        let dispatcher = AgentToolDispatcher(artifactsDirectory: dir, deviceController: devices)
        await dispatcher.setReactiveWatcherProviders(threadID: threadID, pullRequestWatcher: nil)

        let opened = await dispatcher.dispatch(
            AgentToolCall(
                id: "o1", name: "device",
                argumentsJSON: #"{"action":"open","deviceId":"emulator-5554","owner":"spoofed-owner"}"#))
        #expect(!opened.isError && opened.contentJSON.contains(expectedOwner))

        let acted = await dispatcher.dispatch(
            AgentToolCall(
                id: "a1", name: "device",
                argumentsJSON: #"{"deviceId":"emulator-5554","action":"tap","x":0.5,"y":0.5,"owner":"spoofed-owner"}"#
            ))
        #expect(!acted.isError)

        // Even when the caller passes a spoofed owner, device close uses the thread's deterministic owner
        // and reports the actual shutdown outcome (false for a device Ohm did not boot).
        let closed = await dispatcher.dispatch(
            AgentToolCall(
                id: "c1", name: "device",
                argumentsJSON: #"{"action":"close","deviceId":"emulator-5554","owner":"spoofed-owner","shutdown":true}"#
            ))
        #expect(!closed.isError && closed.contentJSON.contains("\"shutdown\":false"))
        #expect(await !devices.hasActiveLease(for: "emulator-5554"))
    }

    @Test("Android reused serial does not inherit bootedByOhm on open or kill foreign AVD on close")
    func androidReusedSerialDoesNotInheritOwnershipOnOpen() async throws {
        let dir = tempDir()
        let tracker = CommandTracker()
        let isBooted = TestFlag()
        let currentAVD = TestIDs()
        currentAVD.append("Alpha")
        let runner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { exe, args, _ in
            await tracker.record([exe] + args)
            let active = currentAVD.values.last ?? "Alpha"
            if args == ["devices", "-l"] {
                let body =
                    isBooted.value
                    ? "List of devices attached\nemulator-5554 device model:\(active)\n"
                    : "List of devices attached\n"
                return self.output(body)
            }
            if args == ["-list-avds"] { return self.output("Alpha\nBeta\n") }
            if args == ["-s", "emulator-5554", "emu", "avd", "name"] { return self.output("\(active)\nOK\n") }
            if args == ["-s", "emulator-5554", "shell", "getprop", "sys.boot_completed"] { return self.output("1\n") }
            if args == ["-s", "emulator-5554", "emu", "kill"] {
                isBooted.set(false)
                return self.output()
            }
            return self.output(exitCode: 1)
        }
        do {
            let c1 = OhmDeviceController(
                runDirectoryURL: dir, commandRunner: runner,
                detachedLauncher: { _, _ in isBooted.set(true) },
                fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
                isProcessAlive: { $0 == 701 }, currentPID: 701)
            let opened = try await c1.openDevice(id: "avd:Alpha", owner: "cli")
            #expect(opened.device.id == "emulator-5554" && opened.bootedByOhm)
        }
        // User quits Alpha and starts Beta, which reuses emulator-5554.
        currentAVD.append("Beta")
        let c2 = makeController(
            dir: dir, fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
            isProcessAlive: { $0 == 702 }, currentPID: 702, runner: runner)
        let openedBeta = try await c2.openDevice(id: "emulator-5554", owner: "cli")
        #expect(openedBeta.wasAlreadyBooted && !openedBeta.bootedByOhm)
        let didShutdown = try await c2.closeDevice(id: "emulator-5554", owner: "cli")
        #expect(!didShutdown)
        #expect(!(await tracker.commands.contains { $0.suffix(2) == ["emu", "kill"] }))
    }

    @Test("act rejects mismatched reused Android serial without sending input to the new AVD")
    func androidReusedSerialActRejectsMismatchWithoutSendingInput() async throws {
        let dir = tempDir()
        let tracker = CommandTracker()
        let isBooted = TestFlag()
        let currentAVD = TestIDs()
        currentAVD.append("Alpha")
        let runner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { exe, args, _ in
            await tracker.record([exe] + args)
            let active = currentAVD.values.last ?? "Alpha"
            if args == ["devices", "-l"] {
                let body =
                    isBooted.value
                    ? "List of devices attached\nemulator-5554 device model:\(active)\n"
                    : "List of devices attached\n"
                return self.output(body)
            }
            if args == ["-list-avds"] { return self.output("Alpha\nBeta\n") }
            if args == ["-s", "emulator-5554", "emu", "avd", "name"] { return self.output("\(active)\nOK\n") }
            if args == ["-s", "emulator-5554", "shell", "getprop", "sys.boot_completed"] { return self.output("1\n") }
            return self.output()
        }
        let controller = OhmDeviceController(
            runDirectoryURL: dir, commandRunner: runner,
            detachedLauncher: { _, _ in isBooted.set(true) },
            fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
            isProcessAlive: { _ in true }, currentPID: getpid())
        let opened = try await controller.openDevice(id: "avd:Alpha", owner: "owner-a")
        #expect(opened.device.id == "emulator-5554" && opened.bootedByOhm)

        // Alpha exits and Beta takes emulator-5554.
        currentAVD.append("Beta")
        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "emulator-5554", action: .button(.home), owner: "owner-b")
        }
        #expect(await !controller.hasActiveLease(for: "emulator-5554"))
        #expect(await !controller.isOwnedBoot("emulator-5554"))
        #expect(!(await tracker.commands.contains { $0.suffix(3) == ["input", "keyevent", "KEYCODE_HOME"] }))
    }

    @Test("Transient adb failure during act throws and preserves lease and owned boot state")
    func androidTransientAdbFailurePreservesOwnership() async throws {
        let dir = tempDir()
        let tracker = CommandTracker()
        let isBooted = TestFlag()
        let adbFails = TestFlag()
        let runner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { exe, args, _ in
            await tracker.record([exe] + args)
            if args == ["devices", "-l"] {
                let body =
                    isBooted.value
                    ? "List of devices attached\nemulator-5554 device model:Alpha\n"
                    : "List of devices attached\n"
                return self.output(body)
            }
            if args == ["-list-avds"] { return self.output("Alpha\n") }
            if args == ["-s", "emulator-5554", "emu", "avd", "name"] {
                return adbFails.value ? self.output(exitCode: 1) : self.output("Alpha\nOK\n")
            }
            if args == ["-s", "emulator-5554", "shell", "getprop", "sys.boot_completed"] { return self.output("1\n") }
            return self.output()
        }
        let controller = OhmDeviceController(
            runDirectoryURL: dir, commandRunner: runner,
            detachedLauncher: { _, _ in isBooted.set(true) },
            fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
            isProcessAlive: { _ in true }, currentPID: getpid())
        let opened = try await controller.openDevice(id: "avd:Alpha", owner: "owner-a")
        #expect(opened.device.id == "emulator-5554" && opened.bootedByOhm)

        adbFails.set(true)
        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "emulator-5554", action: .button(.home), owner: "owner-a")
        }
        #expect(await controller.hasActiveLease(for: "emulator-5554"))
        #expect(await controller.isOwnedBoot("emulator-5554"))
        #expect(!(await tracker.commands.contains { $0.suffix(3) == ["input", "keyevent", "KEYCODE_HOME"] }))

        // A second controller must also reject act instead of bypassing the unverifiable persisted AVD lock.
        let otherController = makeController(
            dir: dir, fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
            isProcessAlive: { _ in true }, currentPID: getpid() + 1, runner: runner)
        await #expect(throws: OhmDeviceError.self) {
            try await otherController.act(deviceID: "emulator-5554", action: .button(.home), owner: "owner-b")
        }
        #expect(!(await tracker.commands.contains { $0.suffix(3) == ["input", "keyevent", "KEYCODE_HOME"] }))

        // closeDevice during transient adb failure must not kill the emulator or drop ownership.
        let closed = try await controller.closeDevice(id: "emulator-5554", owner: "owner-a", forceShutdown: true)
        #expect(!closed)
        #expect(await controller.hasActiveLease(for: "emulator-5554"))
        #expect(await controller.isOwnedBoot("emulator-5554"))
        #expect(!(await tracker.commands.contains { $0.suffix(2) == ["emu", "kill"] }))
    }

    private func makeTestImageData(type uti: String) -> Data {
        let ctx = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, uti as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    // MARK: - Actions - Live Smoke Check

    @Test("Live simctl list smoke check when Xcode is installed")
    func liveSimctlSmoke() async {
        let report = await OhmDeviceController(runDirectoryURL: tempDir())
            .listDevices(forceRefresh: true, includePhysical: false)
        if report.xcodeAvailable { #expect(report.devices.contains { $0.platform.isAppleSimulator }) }
    }

    // MARK: - Actions - Tool & CLI Wiring

    @Test("Dispatches device_list, schedule_task CRUD, and routes ohm device/schedule subcommands")
    func toolAndCLIWiring() async throws {
        let dir = tempDir()
        let dispatcher = AgentToolDispatcher(
            artifactsDirectory: dir,
            deviceController: makeController(dir: dir, runner: { _, _, _ in self.output(exitCode: 1) }),
            scheduledTaskStore: OhmScheduledTaskStore(storeURL: dir.appendingPathComponent("tasks.json")))
        await dispatcher.setReactiveWatcherProviders(threadID: UUID(), pullRequestWatcher: nil)

        let devList = await dispatcher.dispatch(
            AgentToolCall(id: "d1", name: "device", argumentsJSON: #"{"action":"list"}"#))
        #expect(!devList.isError && devList.contentJSON.contains("\"devices\""))

        let needsApproval = await dispatcher.dispatch(
            AgentToolCall(
                id: "s0", name: "schedule_task",
                argumentsJSON:
                    #"{"action":"create","title":"Check","prompt":"ping","scheduleType":"interval","everySeconds":60}"#
            ))
        #expect(needsApproval.isError)
        let created = await dispatcher.dispatch(
            AgentToolCall(
                id: "s1", name: "schedule_task",
                argumentsJSON:
                    #"{"action":"create","title":"Check","prompt":"ping","scheduleType":"interval","everySeconds":60}"#
            ),
            context: AgentPolicyContext(trustDialMode: .handsFree))
        #expect(!created.isError)
        let listed = await dispatcher.dispatch(
            AgentToolCall(id: "s2", name: "schedule_task", argumentsJSON: #"{"action":"list"}"#))
        #expect(listed.contentJSON.contains("Check"))

        // Updating a one-shot task to recurring must request Auto approval and refuse if declined.
        let onceCreated = await dispatcher.dispatch(
            AgentToolCall(
                id: "s3", name: "schedule_task",
                argumentsJSON:
                    #"{"action":"create","title":"Once","prompt":"ping once","scheduleType":"once","runAt":"2030-01-01T00:00:00Z"}"#
            ),
            context: AgentPolicyContext(trustDialMode: .ask))
        #expect(!onceCreated.isError)
        let onceID = try #require(OhmJSON.parseObject(onceCreated.contentJSON)?["id"] as? String)
        let askedUpgrade = Mutex<[AgentApprovalRequest]>([])
        let decliningAuto = AgentPolicyContext(
            trustDialMode: .ask,
            approvalHandler: { request in
                askedUpgrade.withLock { $0.append(request) }
                return false
            })
        for recurringArgs in [
            #"{"action":"update","id":"\#(onceID)","scheduleType":"interval","everySeconds":60}"#,
            #"{"action":"update","id":"\#(onceID)","scheduleType":"fixed_time","hour":9,"minute":0}"#,
        ] {
            let declined = await dispatcher.dispatch(
                AgentToolCall(id: "s4", name: "schedule_task", argumentsJSON: recurringArgs),
                context: decliningAuto)
            #expect(declined.isError)
        }
        #expect(askedUpgrade.withLock { $0 }.count == 2)
        let afterDecline = await dispatcher.dispatch(
            AgentToolCall(id: "s5", name: "schedule_task", argumentsJSON: #"{"action":"list"}"#))
        #expect(afterDecline.contentJSON.contains("\"once\""))
        let approvedUpgrade = await dispatcher.dispatch(
            AgentToolCall(
                id: "s6", name: "schedule_task",
                argumentsJSON:
                    #"{"action":"update","id":"\#(onceID)","scheduleType":"interval","everySeconds":120}"#),
            context: AgentPolicyContext(trustDialMode: .ask, approvalHandler: { _ in true }))
        #expect(!approvedUpgrade.isError)
        #expect(approvedUpgrade.contentJSON.contains("\"interval\""))
        let declinedPromptEdit = await dispatcher.dispatch(
            AgentToolCall(
                id: "s7", name: "schedule_task",
                argumentsJSON: #"{"action":"update","id":"\#(onceID)","prompt":"changed"}"#),
            context: decliningAuto)
        #expect(declinedPromptEdit.isError)
        #expect(askedUpgrade.withLock { $0 }.count == 3)

        let blockedAct = await dispatcher.dispatch(
            AgentToolCall(
                id: "d2", name: "device",
                argumentsJSON: #"{"deviceId":"X","action":"tap","x":0.5,"y":0.5}"#),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(blockedAct.isError)

        // Merged `device` keeps read-only actions allowed in Look mode and mutating ones blocked.
        let lookList = await dispatcher.dispatch(
            AgentToolCall(id: "d3", name: "device", argumentsJSON: #"{"action":"list"}"#),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(!lookList.isError)
        let blockedOpen = await dispatcher.dispatch(
            AgentToolCall(id: "d3b", name: "device", argumentsJSON: #"{"deviceId":"X","action":"open"}"#),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(blockedOpen.isError)

        let privateCtx = AgentPolicyContext(isPrivateSpace: true)
        #expect(
            await dispatcher.dispatch(
                AgentToolCall(id: "d4", name: "device", argumentsJSON: #"{"deviceId":"X","action":"snapshot"}"#),
                context: privateCtx
            ).isError)
        #expect(
            await dispatcher.dispatch(
                AgentToolCall(id: "d5", name: "device", argumentsJSON: #"{"action":"list"}"#),
                context: privateCtx
            ).isError)

        for cmd in ["device", "schedule"] {
            #expect(OhmCLIArgParser.routeTopLevel([cmd, "list"]) == .subcommand(cmd, ["list"]))
        }
    }

    @Test("Coalesces concurrent forceRefresh discovery calls and caches verified AVD bindings briefly")
    func coalescedDiscoveryAndAVDCache() async throws {
        let dir = tempDir()
        let probeCount = TestCounter()
        let avdNameCount = TestCounter()
        let clock = TestClock()
        let isBooted = TestFlag()
        let failTap = TestFlag()
        let runner: @Sendable (String, [String], Data?) async throws -> OhmCommandOutput = { _, args, _ in
            if args == ["simctl", "list", "devices", "available", "-j"] {
                _ = await probeCount.next()
                try? await Task.sleep(for: .milliseconds(40))
                return self.output(#"{"devices":{}}"#)
            }
            if args == ["devices", "-l"] {
                let body =
                    isBooted.value
                    ? "List of devices attached\nemulator-5554 device model:Alpha\n"
                    : "List of devices attached\n"
                return self.output(body)
            }
            if args == ["-list-avds"] { return self.output("Alpha\n") }
            if args == ["-s", "emulator-5554", "emu", "avd", "name"] {
                _ = await avdNameCount.next()
                return self.output("Alpha\nOK\n")
            }
            if args == ["-s", "emulator-5554", "shell", "getprop", "sys.boot_completed"] { return self.output("1\n") }
            if args.contains("tap") && failTap.value {
                return OhmCommandOutput(stdout: Data(), stderr: Data("adb offline".utf8), exitCode: 1)
            }
            return self.output()
        }
        let controller = OhmDeviceController(
            runDirectoryURL: dir, commandRunner: runner,
            detachedLauncher: { _, _ in isBooted.set(true) },
            fileExists: { $0.hasSuffix("/adb") || $0.hasSuffix("/emulator") },
            now: { clock.current }, isProcessAlive: { _ in true }, currentPID: getpid())

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask { _ = await controller.listDevices(forceRefresh: true, includePhysical: false) }
            }
        }
        #expect(await probeCount.current == 1)

        let opened = try await controller.openDevice(id: "avd:Alpha", owner: "owner-a")
        #expect(opened.device.id == "emulator-5554")
        let beforeActs = await avdNameCount.current
        _ = try await controller.act(deviceID: "emulator-5554", action: .tap(x: 10, y: 20), owner: "owner-a")
        _ = try await controller.act(deviceID: "emulator-5554", action: .tap(x: 10, y: 20), owner: "owner-a")
        #expect(await avdNameCount.current == beforeActs + 1)

        // An adb error invalidates the cached AVD binding so the next act re-verifies fresh.
        failTap.set(true)
        await #expect(throws: OhmDeviceError.self) {
            _ = try await controller.act(deviceID: "emulator-5554", action: .tap(x: 10, y: 20), owner: "owner-a")
        }
        failTap.set(false)
        _ = try await controller.act(deviceID: "emulator-5554", action: .tap(x: 10, y: 20), owner: "owner-a")
        #expect(await avdNameCount.current == beforeActs + 2)
    }

    @Test("Rejects non-ASCII text on Android without calling adb input text or tap")
    func androidRejectsNonASCIIWithoutNPE() async throws {
        let tracker = CommandTracker()
        let xml = """
            <?xml version='1.0' encoding='UTF-8' ?>
            <hierarchy rotation="0"><node text="Search" class="android.widget.EditText" clickable="true" bounds="[100,100][500,200]" /></hierarchy>
            """
        let controller = makeAdbController(tracker: tracker) { args in
            args.contains("uiautomator") ? self.output(xml) : nil
        }
        _ = try await controller.snapshot(deviceID: "emulator-5554")

        for text in ["héllo", "Ohm 👋", "日本語"] {
            await #expect(throws: OhmDeviceError.self) {
                try await controller.act(deviceID: "emulator-5554", action: .type(text: text))
            }
            await #expect(throws: OhmDeviceError.self) {
                try await controller.act(deviceID: "emulator-5554", action: .fill(ref: "e1", text: text))
            }
        }
        let cmds = await tracker.commands
        #expect(!cmds.contains { $0.contains("input") && $0.contains("text") })
        #expect(!cmds.contains { $0.contains("input") && $0.contains("tap") })
    }

    @Test("iOS Simulator Unicode type and fill use pbcopy plus HID paste with fallback")
    func iosSimulatorUnicodePasteAndFallback() async throws {
        let tracker = CommandTracker()
        let hidOps = HIDOpTracker()
        let pasteSucceeds = TestFlag()
        pasteSucceeds.set(true)
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"UNI-SIM","name":"Unicode Sim","state":"Booted","isAvailable":true}
            ]}}
            """
        let controller = OhmDeviceController(
            runDirectoryURL: tempDir(),
            commandRunner: { exe, args, input in
                await tracker.record([exe] + args + [input.map { String(decoding: $0, as: UTF8.self) } ?? ""])
                return args.contains("list") ? self.output(simJSON) : self.output()
            },
            simulatorHIDOverride: { _, op in
                await hidOps.record(op)
                switch op {
                case .paste:
                    return OhmDeviceActionResult(
                        ok: pasteSucceeds.value,
                        method: pasteSucceeds.value ? "simulatorKit-hid" : "hid-unavailable")
                case .tap:
                    return OhmDeviceActionResult(ok: true, method: "simulatorKit-hid")
                case .typeText:
                    return OhmDeviceActionResult(ok: true, method: "simulatorKit-hid")
                }
            })

        let typed = try await controller.act(deviceID: "UNI-SIM", action: .type(text: "café 👋"))
        #expect(typed.ok && typed.method == "simulatorKit-paste")
        #expect(await tracker.commands.contains { $0.contains("pbcopy") && $0.last == "café 👋" })
        #expect(await hidOps.ops == [.paste])

        pasteSucceeds.set(false)
        let fallback = try await controller.act(deviceID: "UNI-SIM", action: .type(text: "日本語"))
        #expect(!fallback.ok && fallback.method == "simctl-pbcopy-only")
        #expect(await tracker.commands.contains { $0.contains("pbcopy") && $0.last == "日本語" })
    }

    @Test("closeDevice marks lease closing before awaiting shutdown so concurrent attaches are rejected")
    func closeDeviceRejectsConcurrentAttachDuringShutdown() async throws {
        let gate = AsyncGate()
        let shutdownEntered = AsyncGate()
        let simJSON = """
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-2":[
              {"udid":"RACE-SIM","name":"Race Sim","state":"Shutdown","isAvailable":true}
            ]}}
            """
        let controller = makeController(runner: { _, args, _ in
            if args.contains("list") { return self.output(simJSON) }
            if args.contains("shutdown") {
                await shutdownEntered.open()
                await gate.wait()
            }
            return self.output()
        })

        _ = try await controller.openDevice(id: "RACE-SIM", owner: "owner-a")
        let closingTask = Task {
            try await controller.closeDevice(id: "RACE-SIM", owner: "owner-a", forceShutdown: true)
        }
        await shutdownEntered.wait()

        // Concurrent viewer attach, primary open, and act must all be rejected while shutdown is in flight.
        await #expect(throws: OhmDeviceError.self) {
            try await controller.openOrAttach(id: "RACE-SIM", owner: "orbit-device-dock", asViewer: true)
        }
        await #expect(throws: OhmDeviceError.self) {
            try await controller.openDevice(id: "RACE-SIM", owner: "owner-b")
        }
        await #expect(throws: OhmDeviceError.self) {
            try await controller.act(deviceID: "RACE-SIM", action: .openURL("https://example.com"), owner: "owner-a")
        }
        #expect(await !controller.canShutDown(deviceID: "RACE-SIM", owner: "owner-a"))

        // Second closeDevice while closing is a no-op returning false.
        let duplicateClose = try await controller.closeDevice(id: "RACE-SIM", owner: "owner-a", forceShutdown: true)
        #expect(!duplicateClose)

        await gate.open()
        #expect(try await closingTask.value)
        #expect(await !controller.hasActiveLease(for: "RACE-SIM"))

        // Once shutdown completes, reopening succeeds cleanly.
        let reopened = try await controller.openDevice(id: "RACE-SIM", owner: "owner-b")
        #expect(reopened.leaseOwner == "owner-b")
    }
}

private actor HIDOpTracker {
    var ops: [SimulatorHIDOperation] = []
    func record(_ op: SimulatorHIDOperation) { ops.append(op) }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume() }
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
    var current: Int { value }
    func next() -> Int {
        value += 1
        return value
    }
}

private actor LockProbe {
    var result: (fileExists: Bool, lockAcquiredDuringShutdown: Bool) = (false, true)
    func record(fileExists: Bool, lockAcquiredDuringShutdown: Bool) {
        result = (fileExists, lockAcquiredDuringShutdown)
    }
}

private actor CancellationProbe {
    var shutdownCalled = false
    var wasCancelled = false
    func record(cancelled: Bool) {
        shutdownCalled = true
        wasCancelled = cancelled
    }
}

private final class TestIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var values: [String] { lock.withLock { storage } }
    func append(_ value: String) { lock.withLock { storage.append(value) } }
}

private final class TestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false
    var value: Bool { lock.withLock { storage } }
    func set(_ newValue: Bool) { lock.withLock { storage = newValue } }
}
