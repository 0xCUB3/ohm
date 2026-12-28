import Foundation
import OhmAgentRuntime

/// The other agents on this Mac that use Ohm, such as Claude Code and Codex. One switch connects all of them.
enum OhmConnectedAgents {
    // MARK: - Static Variables

    /// The agents Ohm has seen here, so one installed later is connected and one the person took out isn't.
    private static let knownKey = "ohm.cli.knownAgents"
    static let binary = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path

    // MARK: - Actions

    /// The agents that are here, by name.
    @concurrent static func names() async -> [String] {
        ExternalAgentSetup().detectClients().filter(\.isDetected).map(\.displayName)
    }

    /// Connects every agent that is here, or takes Ohm out of all of them. Returns why it couldn't, by agent.
    @concurrent static func set(isOn: Bool) async -> [String] {
        let setup = ExternalAgentSetup()
        let clients = setup.detectClients().filter { isOn ? $0.isDetected : $0.isRegistered }
        do {
            if isOn { try setup.installCLISymlink(from: binary) } else { try setup.removeCLISymlink(from: binary) }
        } catch ExternalAgentSetupError.pathOccupied {
            // The person keeps something else there. The agents run the tool from inside the app.
        } catch { return [error.localizedDescription] }
        let failures = clients.compactMap { client -> String? in
            do {
                if isOn {
                    try setup.connect(target: .client(client.client), bundledBinaryPath: binary)
                } else {
                    try setup.disconnect(target: .client(client.client), bundledBinaryPath: binary)
                }
                return nil
            } catch { return "\(client.displayName): \(error.localizedDescription)" }
        }
        remember(setup.detectClients())
        return failures
    }

    /// Brings the connected agents up to date with this Ohm, and connects one that is new here. Nothing is touched
    /// before the person has connected any.
    static func keepUp(binary: String) {
        let setup = ExternalAgentSetup()
        let clients = setup.detectClients()
        guard clients.contains(where: \.isRegistered) else { return }
        let known = UserDefaults.standard.stringArray(forKey: knownKey).map(Set.init)
        for client in clients where client.isDetected {
            let isNew = !client.isRegistered && known?.contains(client.client.rawValue) == false
            let isOutdated =
                client.isRegistered && !client.isCurrent(binaryPath: ExternalAgentSetup.defaultCLILinkPath)
                && !client.isCurrent(binaryPath: binary)
            guard isNew || isOutdated else { continue }
            _ = try? setup.connect(target: .client(client.client), bundledBinaryPath: binary)
        }
        remember(clients)
    }

    private static func remember(_ clients: [ExternalAgentClientStatus]) {
        UserDefaults.standard.set(clients.filter(\.isDetected).map(\.client.rawValue), forKey: knownKey)
    }
}
