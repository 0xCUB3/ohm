import SwiftUI

/// Ohm's Passwords, laid out as Apple's: categories, the items of one, and everything about the selected
/// item. On iPhone the three follow one another.
struct OrbitPasswordsView: View {
    // MARK: - Variables

    @Bindable var model: OrbitPasswordsModel
    var onDone: (() -> Void)?

    @State private var column = NavigationSplitViewColumn.sidebar
    #if os(macOS)
        @Environment(\.appearsActive) private var appearsActive
    #else
        @Environment(\.scenePhase) private var scenePhase
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        content
            .task(id: model.loadKey) { await model.load() }
            .task(id: model.unlockedUntil) { await model.lockWhenDue() }
            .onChange(of: model.isSpaceLocked) { _, isLocked in if isLocked { model.lock() } }
            .onDisappear { model.lock() }
            .sheet(item: $model.draft) { OrbitPasswordEditor(model: model, draft: $0) }
            .confirmationDialog(deletionTitle, isPresented: isDeleting) {
                Button("Delete", role: .destructive) {
                    let doomed = model.deleting
                    Task { await model.delete(doomed) }
                }
            } message: {
                Text("You can’t undo this. Passwords kept in Apple Passwords stay there.")
            }
            #if os(macOS)
                // A page may have saved a password meanwhile.
                .onChange(of: appearsActive) { _, isActive in if isActive { Task { await model.load() } } }
            #else
                .onChange(of: scenePhase) { _, phase in if phase == .background { model.lock() } }
            #endif
    }

    // MARK: - Actions - Layout

    @ViewBuilder
    private var content: some View {
        if model.isUnlocked {
            NavigationSplitView(preferredCompactColumn: $column) {
                OrbitPasswordsSidebar(model: model, onOpen: { column = .content })
                    .toolbar { doneButton }
                    #if os(macOS)
                        .navigationSplitViewColumnWidth(min: 210, ideal: 226, max: 280)
                    #endif
            } content: {
                OrbitPasswordsList(model: model)
                    #if os(macOS)
                        .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 420)
                    #endif
            } detail: {
                OrbitPasswordsSelection(model: model)
            }
            #if os(iOS)
                .onAppear { if horizontalSizeClass == .regular { column = .content } }
            #endif
        } else {
            NavigationStack {
                OrbitPasswordsLockedView(model: model)
                    .navigationTitle("Passwords")
                    #if os(iOS)
                        .toolbarTitleDisplayMode(.inline)
                    #endif
                    .toolbar { doneButton }
            }
        }
    }

    @ToolbarContentBuilder
    private var doneButton: some ToolbarContent {
        if let onDone {
            ToolbarItem(placement: .cancellationAction) { Button("Done", action: onDone) }
        }
    }

    // MARK: - Actions - Deleting

    private var isDeleting: Binding<Bool> {
        Binding(get: { !model.deleting.isEmpty }, set: { if !$0 { model.deleting = [] } })
    }

    private var deletionTitle: Text {
        model.deleting.count == 1
            ? Text("Delete “\(model.deleting[0].title)”?") : Text("Delete \(model.deleting.count) passwords?")
    }
}

/// What stands in the window's place until the device owner approves.
private struct OrbitPasswordsLockedView: View {
    // MARK: - Variables

    let model: OrbitPasswordsModel

    var body: some View {
        VStack(spacing: 6) {
            tile.padding(.bottom, 18)
            if let space = model.space, model.isSpaceLocked {
                Text("“\(space.settings.name)” Is Locked").font(.title.bold())
                Text("Unlock the Space to see its passwords.")
                Button("Unlock…") { Task { await model.spaceAccess.unlock(space) } }
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 14)
            } else {
                Text("Passwords Is Locked").font(.title.bold())
                Text("Unlock to see the passwords saved in Ohm.")
                Button("Unlock…") { Task { await model.unlock() } }
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 14)
                if let failure = model.failure {
                    Text(verbatim: failure).font(.subheadline).foregroundStyle(OhmStatusTone.danger.color)
                }
            }
        }
        .controlSize(.large)
        .multilineTextAlignment(.center)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: [model.spaceID?.uuidString, String(model.isSpaceLocked)]) { await model.open() }
    }

    // MARK: - Actions - Layout

    /// A key under a lock, as Passwords draws its own icon.
    private var tile: some View {
        Image(systemName: "key.fill")
            .font(.system(size: 34, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 66, height: 66)
            .background(.black.gradient, in: .rect(cornerRadius: 15, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(.white, in: .circle)
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    .offset(x: 16, y: 12)
            }
            .accessibilityHidden(true)
    }
}
