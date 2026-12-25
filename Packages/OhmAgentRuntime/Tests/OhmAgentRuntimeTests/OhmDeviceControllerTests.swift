import CoreGraphics
import Darwin
import Foundation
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
        await controller.closeDevice(id: "USER-1", owner: "chat-2", forceShutdown: true)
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
        await controller.closeDevice(id: "SIM-HARMONY", owner: "orbit-device-dock", forceShutdown: true)
        #expect(await controller.hasActiveLease(for: "SIM-HARMONY"))
        #expect(await !tracker.commands.contains { $0.contains("shutdown") && $0.contains("SIM-HARMONY") })

        // Re-attaching and calling detachViewer also preserves Ask's lease.
        _ = try await controller.openOrAttach(id: "SIM-HARMONY", owner: "orbit-device-dock", asViewer: true)
        await controller.detachViewer(id: "SIM-HARMONY", viewerOwner: "orbit-device-dock")
        #expect(await controller.hasActiveLease(for: "SIM-HARMONY"))
        #expect(await !tracker.commands.contains { $0.contains("shutdown") && $0.contains("SIM-HARMONY") })

        // Closing by the primary owner shuts down the Ohm-booted device.
        await controller.closeDevice(id: "SIM-HARMONY", owner: "default", forceShutdown: true)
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
        await controller.closeDevice(id: "LOCKED-SIM", owner: "agent-b", forceShutdown: true)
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
        await dispatcher.setReactiveWatcherProviders(threadID: UUID(), processWatcher: nil, pullRequestWatcher: nil)

        let devList = await dispatcher.dispatch(AgentToolCall(id: "d1", name: "device_list", argumentsJSON: "{}"))
        #expect(!devList.isError && devList.contentJSON.contains("\"devices\""))

        let created = await dispatcher.dispatch(
            AgentToolCall(
                id: "s1", name: "schedule_task",
                argumentsJSON:
                    #"{"action":"create","title":"Check","prompt":"ping","scheduleType":"interval","everySeconds":60}"#
            ))
        #expect(!created.isError)
        let listed = await dispatcher.dispatch(
            AgentToolCall(id: "s2", name: "schedule_task", argumentsJSON: #"{"action":"list"}"#))
        #expect(listed.contentJSON.contains("Check"))

        let blockedAct = await dispatcher.dispatch(
            AgentToolCall(
                id: "d2", name: "device_act",
                argumentsJSON: #"{"deviceId":"X","action":"tap","x":0.5,"y":0.5}"#),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(blockedAct.isError)

        for cmd in ["device", "schedule"] {
            #expect(OhmCLIArgParser.routeTopLevel([cmd, "list"]) == .subcommand(cmd, ["list"]))
        }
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

private actor LockProbe {
    var result: (fileExists: Bool, lockAcquiredDuringShutdown: Bool) = (false, true)
    func record(fileExists: Bool, lockAcquiredDuringShutdown: Bool) {
        result = (fileExists, lockAcquiredDuringShutdown)
    }
}
