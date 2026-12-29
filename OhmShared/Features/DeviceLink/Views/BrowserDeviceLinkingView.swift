import SwiftUI

/// Links this device to a Mac: pick it, check that both screens show one
/// number, and connect. An invite link stands in for a Mac that isn't nearby.
struct BrowserDeviceLinkingView: View {
    // MARK: - Variables

    let deviceLink: DeviceLinkSessionStore
    var onLinked: (() async -> Void)?
    /// Whether onboarding shows it, on its paper instead of a sheet.
    var liesOnSetupPaper = false
    @State private var isSyncingAfterLink = false
    @State private var previouslyPairedIDs: Set<UUID> = []

    private var unlinkedNearby: [BrowserNearbyDevice] {
        let linked = Set(deviceLink.paired.map { $0.id.uuidString.lowercased() })
        return deviceLink.nearby.filter { !linked.contains($0.id.lowercased()) }
    }

    // MARK: - Body

    var body: some View {
        content
            .onAppear { previouslyPairedIDs = Set(deviceLink.paired.map(\.id)) }
            .onChange(of: deviceLink.paired.map(\.id)) { _, current in
                guard let onLinked, !isSyncingAfterLink, current.contains(where: { !previouslyPairedIDs.contains($0) })
                else { return }
                previouslyPairedIDs.formUnion(current)
                isSyncingAfterLink = true
                Task {
                    await onLinked()
                    isSyncingAfterLink = false
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if liesOnSetupPaper {
            // A step of onboarding draws its own title and buttons, since it has no sheet's bar to put them in.
            VStack(spacing: 0) {
                Text("Connect to a Mac").font(.title2.weight(.semibold)).padding(.top, 24)
                form.scrollContentBackground(.hidden)
                cancelButton.buttonStyle(.bordered).controlSize(.large).padding(.bottom, 20)
            }
        } else {
            NavigationStack {
                form
                    .navigationTitle("Connect to a Mac")
                    #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar { ToolbarItem(placement: .cancellationAction) { cancelButton } }
            }
            #if os(macOS)
                .frame(width: 420, height: 330)
            #endif
        }
    }

    private var cancelButton: some View {
        Button("Cancel", action: deviceLink.stopLinking)
            .keyboardShortcut(.cancelAction)
            .disabled(isSyncingAfterLink)
    }

    private var form: some View {
        Form {
            if isSyncingAfterLink {
                OrbitSettingsProgressRow("Syncing your Spaces…")
            } else {
                switch deviceLink.linking {
                case .idle: EmptyView()
                case .choosing: choices
                case .comparing(let mac, nil): OrbitSettingsProgressRow("Connecting to “\(mac)”…")
                case .comparing(let mac, let number?):
                    BrowserLinkNumberSection(
                        mac: mac, number: number, liesOnSetupPaper: liesOnSetupPaper,
                        confirm: deviceLink.confirmLinking)
                case .failed(let reason):
                    Section {
                        Text(verbatim: reason)
                        Button("Try Again", action: deviceLink.startLinking)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var choices: some View {
        Section {
            ForEach(unlinkedNearby) { mac in
                Button {
                    deviceLink.link(with: mac)
                } label: {
                    Label(mac.name, systemImage: mac.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                #if os(macOS)
                    .buttonStyle(.plain)
                #endif
            }
            if unlinkedNearby.isEmpty { OrbitSettingsProgressRow("Looking for Macs nearby…") }
        } footer: {
            Text(
                "Don’t see your Mac? On it, open Ohm Settings > Devices and turn on Let other devices connect. Both devices need to be on the same Wi-Fi."
            )
        }
        Section {
            LabeledContent("Invite link") {
                PasteButton(payloadType: String.self) { items in
                    guard let link = items.first else { return }
                    Task { @MainActor in deviceLink.link(withInvite: link) }
                }
            }
        } footer: {
            Text("For a Mac that isn’t nearby. Copy the link in Ohm Settings > Devices on that Mac.")
            Text(BrowserDeviceLinkAccess.linkingGrants)
        }
    }
}

/// The number to compare with the Mac's screen, and what is left to do.
private struct BrowserLinkNumberSection: View {
    // MARK: - Variables

    let mac: String
    let number: String
    let liesOnSetupPaper: Bool
    let confirm: () -> Void
    @State private var hasConfirmed = false

    // MARK: - Body

    var body: some View {
        Section {
            Text(verbatim: number)
                .speechSpellsOutCharacters()
                .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("device-link-number")
            Text(BrowserDeviceLinkAccess.linkingGrants)
            Button {
                hasConfirmed = true
                confirm()
            } label: {
                Group {
                    if liesOnSetupPaper {
                        // The paper's controls are white, so what they say is ink.
                        Text("Connect").foregroundStyle(BrowserSetupPaper.ink)
                    } else {
                        Text("Connect")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(hasConfirmed)
        } footer: {
            if hasConfirmed {
                Text("Now click Connect on “\(mac)”.")
            } else {
                Text("Check that “\(mac)” shows the same number, then connect on both.")
            }
        }
    }
}
