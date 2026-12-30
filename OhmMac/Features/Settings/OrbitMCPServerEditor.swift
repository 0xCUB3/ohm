import OhmAgentRuntime
import SwiftUI

/// Asks for the MCP server a person adds by hand, or changes the one they have.
struct OrbitMCPServerEditor: View {
    // MARK: - Types

    private enum Kind: Hashable {
        case command
        case remote(OhmUserMCPServer.RemoteKind)
    }

    /// One variable or header.
    private struct Pair: Identifiable {
        let id = UUID()
        var name = ""
        var value = ""

        static func list(_ values: [String: String]) -> [Pair] {
            values.sorted { $0.key < $1.key }.map { Pair(name: $0.key, value: $0.value) }
        }
    }

    // MARK: - Variables

    private let server: OhmUserMCPServer?
    private let onSave: ([OhmUserMCPServer]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var kind = Kind.command
    @State private var command = ""
    @State private var arguments = ""
    @State private var variables: [Pair] = []
    @State private var address = ""
    @State private var headers: [Pair] = []
    @State private var showsValues = false
    @State private var failure: String?

    private var transport: OhmUserMCPServer.Transport {
        func values(_ pairs: [Pair]) -> [String: String] {
            let named = pairs.map { ($0.name.trimmingCharacters(in: .whitespacesAndNewlines), $0.value) }
            return Dictionary(named.filter { !$0.0.isEmpty }) { $1 }
        }
        return switch kind {
        case .command:
            .stdio(
                command: command.trimmingCharacters(in: .whitespacesAndNewlines),
                args: OhmUserMCPServer.words(in: arguments), env: values(variables))
        case .remote(let kind):
            .http(
                url: address.trimmingCharacters(in: .whitespacesAndNewlines), headers: values(headers), kind: kind)
        }
    }

    private var isReady: Bool {
        let main = kind == .command ? command : address
        return ![name, main].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    // MARK: - Initializers

    init(server: OhmUserMCPServer?, onSave: @escaping ([OhmUserMCPServer]) -> Void) {
        (self.server, self.onSave) = (server, onSave)
        _name = State(initialValue: server?.name ?? "")
        switch server?.transport {
        case .stdio(let command, let args, let env):
            _command = State(initialValue: command)
            _arguments = State(initialValue: OhmUserMCPServer.commandLine(of: args))
            _variables = State(initialValue: Pair.list(env))
        case .http(let url, let headers, let kind):
            _kind = State(initialValue: .remote(kind))
            _address = State(initialValue: url)
            _headers = State(initialValue: Pair.list(headers))
        case nil: break
        }
    }

    // MARK: - Body

    var body: some View {
        OrbitSettingsFormSheet(title: server == nil ? "Add" : "Save", isReady: isReady, action: save) {
            field("Name", text: $name, prompt: "github")
            OrbitSettingsPopUp("Type", selection: $kind, width: OrbitSettingsMetrics.fieldWidth) {
                Text("Command").tag(Kind.command)
                Text("HTTP").tag(Kind.remote(.http))
                Text("SSE").tag(Kind.remote(.sse))
            }
            if kind == .command {
                field("Command", text: $command, prompt: "npx")
                field("Arguments", text: $arguments, prompt: "-y @modelcontextprotocol/server-github")
                pairs("Variables", $variables, add: "Add Variable")
            } else {
                field("Address", text: $address, prompt: "https://example.com/mcp")
                pairs("Headers", $headers, add: "Add Header")
            }
            OrbitSettingsCaption(failure: failure)
        }
    }

    // MARK: - Actions - Rows

    private func field(_ title: LocalizedStringResource, text: Binding<String>, prompt: String) -> some View {
        OrbitSettingsRow(title) {
            TextField(text: text, prompt: Text(verbatim: prompt)) { Text(title) }
                .labelsHidden().frame(width: OrbitSettingsMetrics.fieldWidth)
        }
    }

    /// Names and values, which are hidden like passwords since most hold a token.
    private func pairs(
        _ title: LocalizedStringResource, _ pairs: Binding<[Pair]>, add: LocalizedStringResource
    ) -> some View {
        OrbitSettingsRow(title) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(pairs) { $pair in
                    HStack(spacing: 6) {
                        TextField("Name", text: $pair.name).frame(width: 252)
                        Group {
                            if showsValues {
                                TextField("Value", text: $pair.value)
                            } else {
                                SecureField("Value", text: $pair.value)
                            }
                        }
                        .frame(width: 130)
                        Button("Remove", systemImage: "minus.circle") {
                            pairs.wrappedValue.removeAll { $0.id == pair.id }
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove")
                    }
                    .labelsHidden()
                }
                HStack(spacing: 10) {
                    Button {
                        pairs.wrappedValue.append(Pair())
                    } label: {
                        Text(add)
                    }
                    if !pairs.isEmpty { Toggle("Show values", isOn: $showsValues) }
                }
            }
        }
    }

    // MARK: - Actions - Saving

    private func save() {
        let edited = OhmUserMCPServer(
            id: server?.id ?? UUID(), name: name, transport: transport, isEnabled: server?.isEnabled ?? true,
            sourceClient: server?.sourceClient, sourceServerName: server?.sourceServerName)
        do {
            onSave(try server == nil ? OhmMCPServerStore.ohm.add(edited) : OhmMCPServerStore.ohm.update(edited))
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
