import OhmCore
import XCTest

@testable import Ohm

/// The effort chosen for a model is that model's until another is chosen for it.
@MainActor
final class AskEffortPersistenceTests: XCTestCase {
    private let key = "ohm.ask.modelEfforts"
    private let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-effort-\(UUID().uuidString)")
    private var kept: Any?

    override func setUp() async throws {
        kept = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(kept, forKey: key)
        try? FileManager.default.removeItem(at: dir)
    }

    func testAModelKeepsItsEffortUntilSettingsOrTheProviderChangesIt() async throws {
        let store = await makeStore()
        XCTAssertEqual(store.defaultSelection(for: nil as UUID?).effortID, "medium")
        let chat = store.startThread(in: nil).id
        store.setModel(providerID: "claude", modelID: "a", effortID: "high", for: chat)

        // Going to another model takes that one's effort, not this one's, and coming back finds it as it was.
        XCTAssertEqual(try effort(of: "b", in: store), "low")
        store.setModel(providerID: "claude", modelID: "b", effortID: "low", for: chat)
        XCTAssertEqual(try effort(of: "a", in: store), "high")
        XCTAssertEqual(store.startThread(in: nil).effortID, "high")

        // A chat that names a model and no effort goes by that model's.
        store.setModel(providerID: "claude", modelID: "b", effortID: nil, for: chat)
        XCTAssertEqual(store.selection(of: try XCTUnwrap(store.thread(chat))).effortID, "low")

        // A folder's own effort comes before the remembered one, which stands in where the folder names none.
        let folder = dir.appending(path: "project").path
        var settings = ChatFolderSettings()
        (settings.providerID, settings.modelID, settings.effortID) = ("claude", "a", "low")
        store.keep(settings, for: folder)
        XCTAssertEqual(store.startThread(in: nil, workspacePath: folder).effortID, "low")
        settings.effortID = nil
        store.keep(settings, for: folder)
        XCTAssertEqual(store.startThread(in: nil, workspacePath: folder).effortID, "high")

        let relaunched = await makeStore()
        XCTAssertEqual(relaunched.startThread(in: nil).effortID, "high")
        XCTAssertEqual(try effort(of: "a", in: relaunched, on: UUID()), "medium", "Each Mac has its own.")

        let changed = await makeStore(levels: ["low", "medium"])
        XCTAssertEqual(changed.startThread(in: nil).effortID, "medium", "A level that is gone counts for nothing.")

        _ = await relaunched.applyProviderSettings(
            RemoteProviderSettingsPatch(providerID: "claude", defaultEffortID: "low"), scope: .thisMac)
        XCTAssertEqual(relaunched.startThread(in: nil).effortID, "low", "What Settings changes wins.")
    }

    private func effort(of modelID: String, in store: AskSessionStore, on hostID: UUID? = nil) throws -> String? {
        let model = try XCTUnwrap(store.provider("claude")?.models.first { $0.id == modelID })
        return store.effort(for: model, of: "claude", on: hostID)
    }

    private func makeStore(levels: [String] = ["low", "medium", "high"]) async -> AskSessionStore {
        let store = AskSessionStore(
            local: EffortStubBackend(levels: levels), remote: EffortStubBackend(levels: []),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive(url: dir.appending(path: "\(UUID().uuidString)/threads.json")))
        await store.refreshProviders()
        return store
    }
}

/// One provider with model `a`, its default, and model `b`, which starts lower.
@MainActor
private final class EffortStubBackend: BrowserAskBackend {
    private let models: [RemoteProviderModel]

    init(levels: [String]) {
        let efforts = levels.map { RemoteProviderEffort(id: $0, title: $0) }
        models = [
            RemoteProviderModel(id: "a", title: "A", efforts: efforts, defaultEffortID: "medium", isDefault: true),
            RemoteProviderModel(id: "b", title: "B", efforts: efforts, defaultEffortID: "low", isDefault: false),
        ]
    }

    private func snapshot(effortID: String? = nil) -> RemoteProviderSettingsSnapshot {
        RemoteProviderSettingsSnapshot(
            defaultProviderID: "claude",
            providers: [
                RemoteProviderStatus(
                    id: "claude", title: "Claude", symbol: "sparkles", isInstalled: true, isEnabled: true,
                    authStatus: "authenticated", defaultEffortID: effortID, models: models)
            ])
    }

    func providers() async -> [BrowserAskProvider] { AskSessionStore.browserProviders(from: snapshot()) }
    func applyProviderSettingsPatch(_ patch: RemoteProviderSettingsPatch) async -> RemoteProviderSettingsSnapshot? {
        snapshot(effortID: patch.defaultEffortID)
    }
    func run(_: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> { AsyncStream { $0.finish() } }
    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, always _: Bool, hostDeviceID _: UUID?) async -> Bool { false }
    func shutdown() async {}
}
