import Foundation
import OhmAgentRuntime

/// The other agents on this Mac that use Ohm, such as Claude Code and Codex. One switch connects all of them.
enum OhmConnectedAgents {
    // MARK: - Static Variables

    /// The agents Ohm has seen here, so one installed later is connected and one the person took out isn't.
    private static let knownKey = "ohm.cli.knownAgents"
    static let binary =
        Bundle.main.url(forResource: "ohm", withExtension: nil, subdirectory: "Helpers")?.path
        ?? Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path

    // MARK: - Actions

    /// The agents that are here, by name.
    @concurrent static func names() async -> [String] {
        ExternalAgentSetup().detectClients().filter(\.isDetected).map(\.displayName)
    }

    /// Connects every agent that is here, or takes Ohm out of all of them. Returns why it couldn't, by agent.
    @concurrent static func set(isOn: Bool) async -> [String] {
        let setup = ExternalAgentSetup()
        let clients = setup.detectClients().filter { isOn ? $0.isDetected : $0.isRegistered }
        // With no agents installed the switch still controls the command line.
        let targets: [ExternalAgentTarget] = clients.isEmpty ? [.allDetected] : clients.map { .client($0.client) }
        let failures = targets.compactMap { target -> String? in
            do {
                if isOn {
                    try setup.connect(target: target, bundledBinaryPath: binary)
                } else {
                    try setup.disconnect(target: target, bundledBinaryPath: binary)
                }
                return nil
            } catch {
                guard case .client(let client) = target else { return error.localizedDescription }
                return "\(client.displayName): \(error.localizedDescription)"
            }
        }
        remember(setup.detectClients())
        return failures
    }

    /// Connect new agents only after the person has connected at least one.
    static func keepUp() {
        guard FileManager.default.isExecutableFile(atPath: binary) else { return }
        let setup = ExternalAgentSetup()
        let known = UserDefaults.standard.stringArray(forKey: knownKey).map(Set.init)
        let clients = setup.refreshConnections(bundledBinaryPath: binary, known: known)
        if clients.contains(where: \.isRegistered) { remember(clients) }
    }

    private static func remember(_ clients: [ExternalAgentClientStatus]) {
        UserDefaults.standard.set(clients.filter(\.isDetected).map(\.client.rawValue), forKey: knownKey)
    }
}
