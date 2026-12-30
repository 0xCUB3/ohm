import OhmAgentRuntime
import SwiftUI

/// The row in Agents settings that opens the MCP servers.
struct OrbitMCPServersRow: View {
    // MARK: - Variables

    @State private var count = 0
    @State private var showsServers = false

    // MARK: - Body

    var body: some View {
        OrbitSettingsRow("MCP servers") {
            HStack(spacing: 8) {
                Button("Manage…") { showsServers = true }
                if count > 0 {
                    Text("\(count) active").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .task(id: showsServers) { count = OhmMCPServerStore.ohm.enabledServers().count }
        .sheet(isPresented: $showsServers) { OrbitMCPServersSheet() }
    }
}

/// The MCP servers Ohm gives its agents, and those the other agents on this Mac have.
private struct OrbitMCPServersSheet: View {
    // MARK: - Types

    /// The server being added or changed.
    private struct Editing: Identifiable {
        let id = UUID()
        let server: OhmUserMCPServer?
    }

    // MARK: - Static Variables

    private static let rowHeight: CGFloat = 45

    // MARK: - Variables

    @State private var servers: [OhmUserMCPServer] = []
    /// Nil until the agents' configs are read.
    @State private var found: [DiscoveredExternalMCPServer]?
    @State private var agent: ExternalAgentClient?
    @State private var editing: Editing?
    @State private var removing: OhmUserMCPServer?
    @State private var failure: String?

    private var agents: [ExternalAgentClient] {
        ExternalAgentClient.allCases.filter { agent in found?.contains { $0.sourceClient == agent } == true }
    }
    private var shown: [DiscoveredExternalMCPServer] {
        (found ?? []).filter { agent == nil || $0.sourceClient == agent }
    }

    // MARK: - Body

    var body: some View {
        OrbitSettingsSheet(height: 520) {
            header("MCP Servers") {
                Button("Add Server…", systemImage: "plus") { editing = Editing(server: nil) }
                    .labelStyle(.titleAndIcon)
            }
            List { ForEach(servers) { row($0) } }
                .orbitSettingsBorder()
                .overlay {
                    if servers.isEmpty {
                        empty("No MCP servers", "Add one here, or from the servers your agents use below.")
                    }
                }
                .frame(height: servers.isEmpty ? 64 : min(CGFloat(servers.count) * Self.rowHeight + 4, 150))
            OrbitSettingsCaption(failure: failure)
            VStack(alignment: .leading, spacing: 2) {
                header("Found in Your Agents") {
                    Picker("Agent", selection: $agent) {
                        Text("All Agents").tag(ExternalAgentClient?.none)
                        if !agents.isEmpty { Divider() }
                        ForEach(agents) { Text(verbatim: $0.displayName).tag(Optional($0)) }
                    }
                    .labelsHidden().orbitSettingsPopUpWidth(OrbitSettingsMetrics.compactPopUpWidth)
                    .disabled(agents.isEmpty)
                }
                Text("Servers from your agents’ own configs. Adding one copies it to Ohm without changing their files.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            List { ForEach(shown) { row($0) } }
                .orbitSettingsBorder()
                .overlay {
                    if found == nil {
                        ProgressView().controlSize(.small)
                    } else if shown.isEmpty {
                        empty("No servers found", nil)
                    }
                }
        }
        .task {
            reload()
            found = await Self.discover()
        }
        .sheet(item: $editing) { editing in
            OrbitMCPServerEditor(server: editing.server) { servers = $0 }
        }
        .confirmationDialog(
            Text("Remove “\(removing?.name ?? "")”?"), isPresented: .isPresent($removing), titleVisibility: .visible
        ) {
            if let removing {
                Button("Remove", role: .destructive) { change { try $0.remove(id: removing.id) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Ohm’s agents can no longer use it. Your other agents keep theirs.")
        }
    }

    // MARK: - Actions - Rows

    private func header(_ title: LocalizedStringResource, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            control()
        }
    }

    private func empty(_ title: LocalizedStringResource, _ detail: LocalizedStringResource?) -> some View {
        VStack(spacing: 3) {
            Text(title)
            if let detail { Text(detail).font(.subheadline) }
        }
        .foregroundStyle(.secondary)
    }

    /// A server's symbol, name and command or address, dimmed when it is off.
    private func label(_ name: String, note: String?, summary: String, isStdio: Bool, isOn: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isStdio ? "terminal" : "globe")
                .foregroundStyle(.secondary).frame(width: 20)
                .accessibilityLabel(isStdio ? Text("Command") : Text("Address"))
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: name).lineLimit(1)
                    if let note {
                        Text(verbatim: note).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                Text(verbatim: summary)
                    .font(.system(.subheadline, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(summary)
            }
            .opacity(isOn ? 1 : 0.55)
            Spacer(minLength: 8)
        }
        .padding(.vertical, 3)
    }

    private func row(_ server: OhmUserMCPServer) -> some View {
        HStack(spacing: 10) {
            label(
                server.name, note: server.sourceClient.map { String(localized: "From \($0.displayName)") },
                summary: server.summary, isStdio: server.isStdio, isOn: server.isEnabled)
            Toggle(
                "Enable \(server.name)",
                isOn: Binding(
                    get: { server.isEnabled }, set: { isOn in change { try $0.setEnabled(isOn, id: server.id) } })
            )
            .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            Button("Edit \(server.name)", systemImage: "pencil") { editing = Editing(server: server) }.help("Edit")
            Button("Remove \(server.name)", systemImage: "trash") { removing = server }.help("Remove")
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    private func row(_ server: DiscoveredExternalMCPServer) -> some View {
        let status = server.status(among: servers)
        return HStack(spacing: 10) {
            label(
                server.name, note: server.isDisabledInSource ? String(localized: "Off") : nil,
                summary: server.summary, isStdio: server.isStdio, isOn: !server.isDisabledInSource)
            HStack(spacing: 5) {
                OrbitProviderIcon(providerID: server.sourceClient.rawValue, size: 14)
                Text(verbatim: server.sourceClient.displayName).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 108, alignment: .leading)
            Group {
                switch status {
                case .notAdded: Button("Add") { change { try $0.add(server) } }
                case .addedDisabled: Button("Turn On") { change { try $0.turnOn(server) } }
                case .changed(let id):
                    Button("Update") { change { try $0.update(id: id, to: server) } }
                        .help("Your copy in Ohm is different. Update makes it match.")
                case .addedEnabled: Text("Added").foregroundStyle(.secondary)
                }
            }
            .frame(width: 66, alignment: .trailing)
        }
    }

    // MARK: - Actions - Servers

    @concurrent private static func discover() async -> [DiscoveredExternalMCPServer] {
        ExternalAgentMCPDiscovery.ohm.servers()
    }

    private func reload() {
        do { servers = try OhmMCPServerStore.ohm.load() } catch { failure = error.localizedDescription }
    }

    private func change(_ edit: (OhmMCPServerStore) throws -> [OhmUserMCPServer]) {
        do { (servers, failure) = (try edit(.ohm), nil) } catch { failure = error.localizedDescription }
    }
}
