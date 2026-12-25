import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

@Suite("FoundationModelsHarness")
struct FoundationModelsHarnessTests {
    @Test("Built-in Apple Intelligence descriptor trails CLI agents")
    func builtInDescriptorPriority() throws {
        let last = try #require(HarnessProviderDescriptor.builtIn.last)
        #expect(last.id == FoundationModelsHarness.providerID)
        #expect(last.displayName == "Apple Intelligence")
        #expect(last.subtitle == "On-device Apple Foundation Models")
        #expect(last.harnessKind == .foundationModels)
        #expect(last.binaryCandidates.isEmpty)
        #expect(last.defaultArguments.isEmpty)
        #expect(last.signInHint == nil)
        #expect(last.symbolName == "apple.intelligence")
        #expect(last.accentHex == 0xAF52DE)
        #expect(!last.supportsCustomArguments)

        #expect(!HarnessKind.agents.contains(.foundationModels))
        #expect(HarnessKind.builtInAskKinds == HarnessKind.agents + [.foundationModels])
    }

    @Test("Model catalog exposes the single on-device model")
    func modelCatalog() {
        let catalog = HarnessModelCatalog()
        let models = catalog.models(for: .foundationModels)
        #expect(models.count == 1)
        #expect(models[0].id == FoundationModelsHarness.defaultModelID)
        #expect(models[0].name == "On-Device")
        #expect(models[0].efforts == [.off])
        #expect(models[0].defaultEffort == .off)
        #expect(!models[0].supportsFast)
        #expect(models[0].isDefault)
        #expect(catalog.displayName(for: FoundationModelsHarness.defaultModelID) == "Apple Intelligence")
        #expect(catalog.displayName(for: FoundationModelsHarness.providerID) == "Apple Intelligence")
    }

    @Test("DiscoveredHarness constructs FoundationModelsHarness transport")
    func makeTransport() {
        let discovered = FoundationModelsHarness.discoveredHarness()
        #expect(discovered.providerID == FoundationModelsHarness.providerID)
        #expect(discovered.baseKindID == FoundationModelsHarness.providerID)
        #expect(discovered.executablePath == FoundationModelsHarness.builtinExecutablePath)
        #expect(discovered.authStatus == .authenticated)
        #expect(discovered.harnessKind == .foundationModels)
        let transport = discovered.makeTransport()
        #expect(transport is FoundationModelsHarness)
        #expect(transport.kind == .foundationModels)
    }

    @Test("Streaming delta helper appends only new prefix extensions")
    func streamingDeltas() {
        #expect(FoundationModelsHarness.appendedDelta(previous: "", current: "Hello") == "Hello")
        #expect(FoundationModelsHarness.appendedDelta(previous: "Hello", current: "Hello world") == " world")
        #expect(FoundationModelsHarness.appendedDelta(previous: "Hello world", current: "Hello world") == "")
        #expect(FoundationModelsHarness.appendedDelta(previous: "Hello world", current: "Hi") == "")
        #expect(FoundationModelsHarness.appendedDelta(previous: "Hello", current: "") == "")
    }

    @Test("Prompt and instruction compaction stay within bounds and keep the trailing question")
    func compaction() {
        let longSystem = String(repeating: "s", count: 2_000)
        let req = HarnessRequest(prompt: "hi", systemPrompt: longSystem)
        let compactedInstructions = FoundationModelsHarness.compactInstructions(from: req)
        #expect(compactedInstructions.count == FoundationModelsHarness.maxInstructionsCharacters)

        let question = "What is the answer?"
        let longPrompt = String(repeating: "context paragraph\n\n", count: 600) + question
        let compactedPrompt = FoundationModelsHarness.compactPrompt(from: longPrompt)
        #expect(compactedPrompt.count <= FoundationModelsHarness.maxPromptCharacters)
        #expect(compactedPrompt.hasSuffix(question))
    }

    @Test("LocalProviderSettingsService resolves Apple Intelligence without an executable on disk")
    func settingsResolution() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-fm-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let unavailableService = LocalProviderSettingsService(
            storageURL: directory.appendingPathComponent("unavailable.json"),
            scanOverride: { _, _ in HarnessDiscoveryReport(loginShell: "/bin/zsh", discoveryPATH: [], harnesses: []) })
        #expect(!unavailableService.snapshot().providers.contains { $0.id == FoundationModelsHarness.providerID })
        #expect(!unavailableService.snapshot().catalog.contains { $0.id == FoundationModelsHarness.providerID })

        let availableService = LocalProviderSettingsService(
            storageURL: directory.appendingPathComponent("available.json"),
            scanOverride: { _, _ in
                HarnessDiscoveryReport(
                    loginShell: "/bin/zsh",
                    discoveryPATH: [],
                    harnesses: [FoundationModelsHarness.discoveredHarness()]
                )
            })
        let snapshot = availableService.snapshot()
        let provider = try #require(snapshot.providers.first { $0.id == FoundationModelsHarness.providerID })
        #expect(provider.isInstalled)
        #expect(provider.isReadyToRun)
        #expect(!provider.isRemovable)
        #expect(provider.models.map(\.id) == [FoundationModelsHarness.defaultModelID])
        #expect(availableService.enabledHarnesses().contains { $0.providerID == FoundationModelsHarness.providerID })
    }

    @Test("Harness lifecycle clears warm state cleanly")
    func lifecycle() async {
        let harness = FoundationModelsHarness()
        let sessionID = UUID()
        #expect(await !harness.hasWarmSession)
        #expect(await !harness.canResumeSession(sessionID: sessionID))
        #expect(await !harness.interrupt())
        await harness.stop()
        #expect(await !harness.hasWarmSession)
    }
}
