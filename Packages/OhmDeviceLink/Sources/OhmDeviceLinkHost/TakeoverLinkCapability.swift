import Foundation
import OhmCore
import OhmDeviceLink

/// Host capability serving remote Live Page streaming, interactive input, 2FA code handoff,
/// and per-thread remote agent surface discovery.
///
/// Requires `.approve` scope AND explicit host-local `allowsRemoteTakeover == true` on the peer.
/// Never broadcasts frames; all frame emissions go through `DeviceLinkHostServer.emitUnicastEvent`.
public final class TakeoverLinkCapability: LinkCapability, @unchecked Sendable {
    // MARK: - Static Variables

    private static let deniedMessage =
        "Remote Live Page is off for this device. Enable it in Ohm Settings → Devices on that Mac."

    // MARK: - Variables

    public let id = TakeoverWire.capabilityID

    private let onListSurfaces: @Sendable (RemoteAgentSurfacesRequest, PeerContext) async -> RemoteAgentSurfacesResponse
    private let onCloseSurface: @Sendable (RemoteCloseSurfaceRequest, PeerContext) async -> Bool
    private let onOpen: @Sendable (TakeoverOpenRequest, PeerContext) async throws -> TakeoverOpenResponse
    private let onUpdate: @Sendable (TakeoverUpdateRequest, PeerContext) async -> TakeoverUpdateResponse
    private let onSubmitCode: @Sendable (TakeoverSubmitCodeRequest, PeerContext) async -> TakeoverSubmitCodeResponse
    private let onStop: @Sendable (TakeoverStopRequest, PeerContext) async -> Bool

    // MARK: - Initializers

    public init(
        onListSurfaces:
            @escaping @Sendable (RemoteAgentSurfacesRequest, PeerContext) async ->
            RemoteAgentSurfacesResponse = { _, _ in RemoteAgentSurfacesResponse(surfaces: []) },
        onCloseSurface: @escaping @Sendable (RemoteCloseSurfaceRequest, PeerContext) async -> Bool = { _, _ in false },
        onOpen: @escaping @Sendable (TakeoverOpenRequest, PeerContext) async throws -> TakeoverOpenResponse,
        onUpdate: @escaping @Sendable (TakeoverUpdateRequest, PeerContext) async -> TakeoverUpdateResponse,
        onSubmitCode: @escaping @Sendable (TakeoverSubmitCodeRequest, PeerContext) async -> TakeoverSubmitCodeResponse,
        onStop: @escaping @Sendable (TakeoverStopRequest, PeerContext) async -> Bool
    ) {
        self.onListSurfaces = onListSurfaces
        self.onCloseSurface = onCloseSurface
        self.onOpen = onOpen
        self.onUpdate = onUpdate
        self.onSubmitCode = onSubmitCode
        self.onStop = onStop
    }

    // MARK: - Actions

    public func minimumScope(for method: String) -> DeviceLinkScope {
        .approve
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        guard peer.allowsRemoteTakeover else {
            return .failure(callID: call.callID, message: Self.deniedMessage)
        }
        switch call.method {
        case "surfaces":
            let request = try JSONDecoder().decode(RemoteAgentSurfacesRequest.self, from: call.payload)
            let response = await onListSurfaces(request, peer)
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(response))
        case "closeSurface":
            let request = try JSONDecoder().decode(RemoteCloseSurfaceRequest.self, from: call.payload)
            let closed = await onCloseSurface(request, peer)
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(closed))
        case "open":
            let request = try JSONDecoder().decode(TakeoverOpenRequest.self, from: call.payload)
            let response = try await onOpen(request, peer)
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(response))
        case "update":
            let request = try JSONDecoder().decode(TakeoverUpdateRequest.self, from: call.payload)
            let response = await onUpdate(request, peer)
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(response))
        case "submitCode":
            let request = try JSONDecoder().decode(TakeoverSubmitCodeRequest.self, from: call.payload)
            let response = await onSubmitCode(request, peer)
            return LinkReply(
                callID: call.callID, ok: response.accepted,
                payload: try JSONEncoder().encode(response),
                errorMessage: response.accepted ? nil : response.errorMessage)
        case "stop":
            let request = try JSONDecoder().decode(TakeoverStopRequest.self, from: call.payload)
            let stopped = await onStop(request, peer)
            return LinkReply(callID: call.callID, ok: stopped)
        default:
            return .failure(callID: call.callID, message: "Unknown takeover method '\(call.method)'")
        }
    }
}
