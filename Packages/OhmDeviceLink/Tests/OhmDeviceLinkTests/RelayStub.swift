import Foundation
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost

/// A host that answers only the agents calls a test gives it an answer for.
struct RelayStub: AgentRelayHosting {
    // MARK: - Variables

    var onListChatSessions: @Sendable () async -> RemoteChatList = { RemoteChatList([]) }
    var onFetchChatSession: @Sendable (RemoteChatSessionRequest) async -> RemoteChatSessionDetail? = { _ in nil }
    var onFetchStepWork: @Sendable (RemoteStepWorkRequest) async -> AgentStepWork? = { _ in nil }
    var onSendChatMessage: @Sendable (RemoteChatSendRequest, PeerContext) async -> RemoteChatSessionDetail? = {
        _, _ in nil
    }
    var onStopChatSession: @Sendable (UUID, String?) async -> Bool = { _, _ in false }
    var onRevokeLease: @Sendable (UUID) async -> Bool = { _ in false }
    var onRestoreLease: @Sendable (UUID) async -> Bool = { _ in false }
    var onChangeFolder: @Sendable (String, ChatFolderSettings) async -> Bool = { _, _ in false }
    var onBrowseFolders: @Sendable (FolderBrowseRequest) async -> FolderListing? = { _ in nil }
    var onMoveChat: @Sendable (ChatMoveRequest, PeerContext) async -> ChatMoveAnswer? = { _, _ in nil }
    var onWeighChat: @Sendable (ChatMoveOffer) async -> ChatMoveTerms? = { _ in nil }
    var onTakePiece: @Sendable (ChatMovePiece) async -> Bool = { _ in false }
    var onTakeChat: @Sendable (ChatMoveArrival) async -> ChatMoveAnswer? = { _ in nil }
    var onHearRoutes: @Sendable ([LinkRoute]) async -> Void = { _ in }
    var onProvideRoutes: @Sendable () async -> [LinkRoute] = { [] }
    var onPresence: @Sendable (DevicePresenceReport) async -> Void = { _ in }
    var onReceipt: @Sendable (AgentNotificationReceipt) async -> Void = { _ in }
    var onRequestAskAccess: @Sendable (PeerContext) async -> RemoteAccessUpgradeResponse = {
        .init(approved: false, grantedScope: $0.effectiveScope)
    }
    var onFetchProviderSettings: @Sendable (Bool) async -> RemoteProviderSettingsSnapshot? = { _ in nil }
    var onWriteTitle: @Sendable (ChatTitleRequest) async -> String? = { _ in nil }
    var onUpdateProviderSettings: @Sendable (RemoteProviderSettingsPatch) async -> RemoteProviderSettingsSnapshot? = {
        _ in nil
    }

    var capability: AgentRelayCapability { AgentRelayCapability { self } }

    // MARK: - Actions

    func listChatSessions() async -> RemoteChatList { await onListChatSessions() }
    func fetchChatSession(_ request: RemoteChatSessionRequest) async -> RemoteChatSessionDetail? {
        await onFetchChatSession(request)
    }
    func fetchStepWork(_ request: RemoteStepWorkRequest) async -> AgentStepWork? { await onFetchStepWork(request) }
    func sendChatMessage(_ request: RemoteChatSendRequest, from peer: PeerContext) async -> RemoteChatSessionDetail? {
        await onSendChatMessage(request, peer)
    }
    func stopChatSession(_ id: UUID, turnID: String?) async -> Bool { await onStopChatSession(id, turnID) }
    func revokeLease(of id: UUID) async -> Bool { await onRevokeLease(id) }
    func restoreLease(of id: UUID) async -> Bool { await onRestoreLease(id) }
    func writeChatTitle(_ request: ChatTitleRequest) async -> String? { await onWriteTitle(request) }
    func changeFolder(_ path: String, _ settings: ChatFolderSettings) async -> Bool {
        await onChangeFolder(path, settings)
    }
    func browseFolders(_ request: FolderBrowseRequest) async -> FolderListing? { await onBrowseFolders(request) }
    func moveChat(_ request: ChatMoveRequest, for peer: PeerContext) async -> ChatMoveAnswer? {
        await onMoveChat(request, peer)
    }
    func takePiece(_ piece: ChatMovePiece) async -> Bool { await onTakePiece(piece) }
    func takeChat(_ arrival: ChatMoveArrival, from _: PeerContext) async -> ChatMoveAnswer? {
        await onTakeChat(arrival)
    }
    func weighChat(_ offer: ChatMoveOffer) async -> ChatMoveTerms? { await onWeighChat(offer) }
    func hearRoutes(_ routes: [LinkRoute], from _: PeerContext) async { await onHearRoutes(routes) }
    func provideRoutes() async -> [LinkRoute] { await onProvideRoutes() }
    func hearPresence(_ report: DevicePresenceReport, from _: PeerContext) async { await onPresence(report) }
    func hearReceipt(_ receipt: AgentNotificationReceipt, from _: PeerContext) async { await onReceipt(receipt) }
    func requestAskAccess(from peer: PeerContext) async -> RemoteAccessUpgradeResponse {
        await onRequestAskAccess(peer)
    }
    func fetchProviderSettings(forceRefresh: Bool) async -> RemoteProviderSettingsSnapshot? {
        await onFetchProviderSettings(forceRefresh)
    }
    func updateProviderSettings(
        _ patch: RemoteProviderSettingsPatch, from _: PeerContext
    ) async -> RemoteProviderSettingsSnapshot? {
        await onUpdateProviderSettings(patch)
    }
}
