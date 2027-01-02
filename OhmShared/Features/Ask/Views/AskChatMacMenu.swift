import SwiftUI

/// Moves a chat to another Mac with the work in its folder or into a folder there, while there is one to move to, and
/// keeps one that is on its way.
struct AskChatMacMenu: View {
    // MARK: - Variables

    let chat: BrowserAskThread
    let ask: AskSessionStore

    // MARK: - Body

    var body: some View {
        if let transit = ask.transit(of: chat.id) {
            Button("Cancel Move to \(transit.macName)", systemImage: "xmark") { ask.stopMove(of: chat.id) }
                .disabled(!transit.canStop)
        } else {
            let macs = ask.macs(toMove: chat.id)
            if !macs.isEmpty {
                Menu("Move to Mac", systemImage: "arrow.left.arrow.right") {
                    ForEach(macs) { AskChatMacItem(chat: chat, mac: $0, ask: ask) }
                        .labelStyle(.titleAndIcon)
                }
            }
        }
    }
}

/// One Mac to move to: at once for a chat without a folder, and else by what becomes of the folder.
private struct AskChatMacItem: View {
    // MARK: - Static Variables

    private static let mostFolders = 6

    // MARK: - Variables

    let chat: BrowserAskThread
    let mac: BrowserAskHost
    let ask: AskSessionStore

    // MARK: - Body

    var body: some View {
        let name = mac.isReachable ? mac.name : String(localized: "\(mac.name) (Offline)")
        if chat.hasTurns, mac.isReachable, let path = chat.workspacePath {
            let own = AskFolder(hostID: chat.hostDeviceID, path: path)
            let folders = ask.recentFolders(on: [mac.id]).filter { $0.path != nil }.prefix(Self.mostFolders)
            Menu(name, systemImage: mac.symbol) {
                Group {
                    Button("Bring “\(ask.name(of: own))”", systemImage: "folder.badge.plus") {
                        ask.move(chat.id, to: mac)
                    }
                    if !folders.isEmpty {
                        Section("Work In") {
                            ForEach(folders) { folder in
                                Button(ask.name(of: folder), systemImage: "folder") {
                                    ask.move(chat.id, to: mac, bringsFolder: false, path: folder.path)
                                }
                            }
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
        } else {
            Button(name, systemImage: mac.symbol) { ask.move(chat.id, to: mac) }.disabled(!mac.isReachable)
        }
    }
}
