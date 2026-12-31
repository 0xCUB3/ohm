import Foundation
import OhmCore
import OhmDeviceLink

@MainActor
public protocol ScreenShareHosting: AnyObject, Sendable {
    func status(for peer: PeerContext) -> ScreenShareStatusResponse
    func request(_ request: ScreenShareRequest, peer: PeerContext) async -> ScreenShareRequestResponse
    func sources(_ request: ScreenShareSourcesRequest, peer: PeerContext) async throws -> ScreenShareSourcesResponse
    func open(_ request: ScreenShareOpenRequest, peer: PeerContext) async throws -> ScreenShareOpenResponse
    func switchSource(_ request: ScreenShareSwitchRequest, peer: PeerContext) async throws -> ScreenShareOpenResponse
    func setMode(_ request: ScreenShareModeRequest, peer: PeerContext) async throws -> ScreenShareMode
    func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse
    func stop(_ request: ScreenShareStopRequest, peer: PeerContext) -> Bool
    func cancel(_ request: ScreenShareCancelRequest, peer: PeerContext) -> Bool
}

public struct ScreenShareLinkCapability: LinkCapability {
    // MARK: - Variables

    public let id = ScreenShareWire.capabilityID
    public let version = ScreenShareWire.version
    private weak var host: (any ScreenShareHosting)?

    // MARK: - Initializers

    public init(host: any ScreenShareHosting) { self.host = host }

    // MARK: - Actions

    public func minimumScope(for method: String) -> DeviceLinkScope {
        method == "status" ? .tabsOnly : .approve
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        guard let host else { throw DeviceLinkError.transportClosed }
        let enabled = peer.effectiveScope >= .approve && peer.allowsScreenSharing
        if call.method == "status" {
            let status = enabled ? await host.status(for: peer) : ScreenShareStatusResponse(availability: .disabled)
            return try DeviceLinkCodec.reply(call, status)
        }
        guard enabled else { return .failure(callID: call.callID, message: "Screen sharing is disabled.") }
        func decode<T: Decodable>(_ type: T.Type) throws -> T { try DeviceLinkCodec.decode(type, from: call) }
        func selection<T: Codable & Sendable>(_ body: () async throws -> T) async throws -> LinkReply {
            let reply: ScreenShareReply<T>
            do { reply = .success(try await body()) } catch let reason as ScreenShareAvailability {
                reply = .denied(reason)
            }
            return try DeviceLinkCodec.reply(call, reply)
        }
        switch call.method {
        case "request":
            return try DeviceLinkCodec.reply(call, await host.request(try decode(ScreenShareRequest.self), peer: peer))
        case "sources":
            return try await selection { try await host.sources(decode(ScreenShareSourcesRequest.self), peer: peer) }
        case "open":
            return try await selection { try await host.open(decode(ScreenShareOpenRequest.self), peer: peer) }
        case "switch":
            return try await selection {
                try await host.switchSource(decode(ScreenShareSwitchRequest.self), peer: peer)
            }
        case "mode":
            return try await selection { try await host.setMode(decode(ScreenShareModeRequest.self), peer: peer) }
        case "update":
            return try DeviceLinkCodec.reply(
                call, await host.update(try decode(TakeoverUpdateRequest.self), peer: peer))
        case "stop":
            return LinkReply(
                callID: call.callID, ok: await host.stop(try decode(ScreenShareStopRequest.self), peer: peer))
        case "cancel":
            return LinkReply(
                callID: call.callID, ok: await host.cancel(try decode(ScreenShareCancelRequest.self), peer: peer))
        default:
            return .failure(callID: call.callID, message: "Unknown screen sharing method.")
        }
    }
}
