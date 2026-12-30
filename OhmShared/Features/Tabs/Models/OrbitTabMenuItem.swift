import SwiftUI

/// One item of a tab's menu, which SwiftUI's menus and UIKit's each draw as their own.
struct OrbitTabMenuItem: Identifiable {
    // MARK: - Variables

    let title: String
    let symbol: String
    var isDestructive = false
    var isEnabled = true
    /// What it opens to, in place of doing something itself.
    var children: [OrbitTabMenuItem] = []
    var perform: @MainActor () -> Void = {}
    /// Two Spaces can have one name, so an item that stands for one takes its ID.
    var spaceID: UUID?

    var id: String { spaceID?.uuidString ?? title }
}

/// A tab's menu items in SwiftUI.
struct OrbitTabMenuItems: View {
    let items: [OrbitTabMenuItem]

    init(_ items: [OrbitTabMenuItem]) { self.items = items }

    var body: some View {
        ForEach(items) { item in
            if item.children.isEmpty {
                Button(item.title, systemImage: item.symbol, role: item.isDestructive ? .destructive : nil) {
                    item.perform()
                }
                .disabled(!item.isEnabled)
            } else {
                Menu(item.title, systemImage: item.symbol) {
                    ForEach(item.children) { child in
                        Button(child.title, systemImage: child.symbol) { child.perform() }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
        }
        .labelStyle(.titleAndIcon)
    }
}
