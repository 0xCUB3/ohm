import Foundation
import OhmCore
import Synchronization

// MARK: - Happy-Eyeballs Multi-Route Dialer (Bonjour LAN + Tailscale TCP/HTTPS)

/// Races only the raw transport connection (`transport.dial`) with Happy-Eyeballs staggering,
/// closes every losing pipe cleanly, and runs ONE Noise handshake on the winning pipe so the
/// host never receives competing sessions from the same peer.
public enum DeviceLinkRouteDialer {
    public struct EstablishedLink: Sendable {
        public let channel: SecureChannel
        public let route: LinkRoute
    }

    private struct ConnectedPipe: Sendable {
        let pipe: any LinkPipe
        let route: LinkRoute
    }

    public static let defaultBonjourHeadStart: Duration = .milliseconds(400)
    public static let defaultAttemptTimeout: Duration = .seconds(6)

    public static func sortRoutes(_ routes: [LinkRoute]) -> [LinkRoute] {
        routes.sorted { rank($0.kind) < rank($1.kind) }
    }

    public static func rank(_ kind: LinkRouteKind) -> Int {
        switch kind {
        case .bonjourLAN: 0
        case .tailscaleTCP: 1
        case .tailscaleHTTPS: 2
        case .directURL: 3
        case .cloudMailbox: 4
        }
    }

    /// Connects the fastest reachable route, closes all losing pipes, and establishes a single
    /// authenticated, key-pinned `SecureChannel` on the winner.
    public static func dial(
        routes rawRoutes: [LinkRoute],
        localIdentity: DeviceIdentity,
        expectedPeerFingerprint: String?,
        preSharedSecret: Data? = nil,
        asksToLink: Bool = false,
        lanTransport: any LinkTransport,
        directTransport: any LinkTransport,
        bonjourHeadStart: Duration = defaultBonjourHeadStart,
        attemptTimeout: Duration = defaultAttemptTimeout,
        handshakeTimeout: Duration? = nil
    ) async throws -> EstablishedLink {
        let routes = sortRoutes(rawRoutes).filter { route in
            transport(for: route.kind, lan: lanTransport, direct: directTransport) != nil
        }
        guard !routes.isEmpty else { throw DeviceLinkError.transportClosed }

        // Step 1: Race only raw TCP/WebSocket connections so the host never sees two Noise handshakes.
        let winningPipe = try await racePipes(
            routes: routes,
            lanTransport: lanTransport,
            directTransport: directTransport,
            bonjourHeadStart: bonjourHeadStart,
            attemptTimeout: attemptTimeout
        )

        // Step 2: Run ONE bounded Noise handshake on the single winning pipe.
        let channel = try await establishChannel(
            over: winningPipe.pipe,
            localIdentity: localIdentity,
            expectedPeerFingerprint: expectedPeerFingerprint,
            preSharedSecret: preSharedSecret,
            asksToLink: asksToLink,
            timeout: handshakeTimeout ?? attemptTimeout
        )
        return EstablishedLink(channel: channel, route: winningPipe.route)
    }

    private static func racePipes(
        routes: [LinkRoute],
        lanTransport: any LinkTransport,
        directTransport: any LinkTransport,
        bonjourHeadStart: Duration,
        attemptTimeout: Duration
    ) async throws -> ConnectedPipe {
        if routes.count == 1 {
            let route = routes[0]
            let transport = transport(for: route.kind, lan: lanTransport, direct: directTransport)!
            let pipe = try await dialPipeWithTimeout(route: route, transport: transport, timeout: attemptTimeout)
            return ConnectedPipe(pipe: pipe, route: route)
        }

        let hasBonjour = routes.contains { $0.kind == .bonjourLAN }
        let hasRemote = routes.contains { $0.kind != .bonjourLAN }

        return try await withThrowingTaskGroup(of: ConnectedPipe.self) { group in
            for (index, route) in routes.enumerated() {
                guard let transport = transport(for: route.kind, lan: lanTransport, direct: directTransport) else {
                    continue
                }
                let delay: Duration
                if hasBonjour && hasRemote && route.kind != .bonjourLAN {
                    let remoteIndex = routes[..<index].filter { $0.kind != .bonjourLAN }.count
                    delay = bonjourHeadStart + .milliseconds(150 * remoteIndex)
                } else {
                    delay = .zero
                }
                group.addTask {
                    if delay > .zero {
                        try await Task.sleep(for: delay)
                    }
                    try Task.checkCancellation()
                    let pipe = try await dialPipeWithTimeout(
                        route: route,
                        transport: transport,
                        timeout: attemptTimeout
                    )
                    if Task.isCancelled {
                        await pipe.close()
                        throw CancellationError()
                    }
                    return ConnectedPipe(pipe: pipe, route: route)
                }
            }

            var winner: ConnectedPipe?
            var lastError: Error = DeviceLinkError.transportClosed

            while true {
                do {
                    guard let candidate = try await group.next() else { break }
                    if winner == nil {
                        winner = candidate
                        group.cancelAll()
                    } else {
                        // Drain and close any extra pipes that finished before cancellation took effect.
                        await candidate.pipe.close()
                    }
                } catch is CancellationError {
                    if winner == nil && Task.isCancelled {
                        group.cancelAll()
                        throw CancellationError()
                    }
                } catch {
                    if winner == nil {
                        lastError = error
                    }
                }
            }

            if let winner {
                return winner
            }
            throw lastError
        }
    }

    private static func dialPipeWithTimeout(
        route: LinkRoute,
        transport: any LinkTransport,
        timeout: Duration
    ) async throws -> any LinkPipe {
        try await withThrowingTaskGroup(of: (any LinkPipe).self) { group in
            group.addTask {
                try await transport.dial(route)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw DeviceLinkError.timeout
            }
            do {
                guard let pipe = try await group.next() else {
                    group.cancelAll()
                    throw DeviceLinkError.transportClosed
                }
                group.cancelAll()
                return pipe
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    private static func establishChannel(
        over pipe: any LinkPipe,
        localIdentity: DeviceIdentity,
        expectedPeerFingerprint: String?,
        preSharedSecret: Data?,
        asksToLink: Bool,
        timeout: Duration
    ) async throws -> SecureChannel {
        let wentSilent = Mutex(false)
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            wentSilent.withLock { $0 = true }
            await pipe.close()
        }
        defer { watchdog.cancel() }
        do {
            let channel = try await SecureChannel.establish(
                over: pipe,
                localIdentity: localIdentity,
                isInitiator: true,
                expectedPeerFingerprint: expectedPeerFingerprint,
                preSharedSecret: preSharedSecret,
                asksToLink: asksToLink
            )
            if Task.isCancelled {
                await channel.close()
                throw CancellationError()
            }
            return channel
        } catch {
            await pipe.close()
            throw wentSilent.withLock { $0 } || error as? DeviceLinkError == .timeout
                ? DeviceLinkError.notResponding : error
        }
    }

    private static func transport(
        for kind: LinkRouteKind,
        lan: any LinkTransport,
        direct: any LinkTransport
    ) -> (any LinkTransport)? {
        if lan.supportedKinds.contains(kind) { return lan }
        if direct.supportedKinds.contains(kind) { return direct }
        return nil
    }
}
