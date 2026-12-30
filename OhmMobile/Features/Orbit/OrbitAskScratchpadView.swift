import Observation
import PencilKit
import SwiftUI
import UIKit

/// Persists unsent iPad scratch pad drawings so leaving a chat or restarting Ohm preserves work.
@Observable
@MainActor
final class OrbitAskScratchpadStore {
    // MARK: - Types

    struct Key: Hashable {
        let chatID: UUID?
        let turnID: UUID?
    }
    struct PersistedState: Codable {
        struct Entry: Codable {
            let chatID: UUID?
            let turnID: UUID?
            let drawing: Data
            let height: CGFloat
        }
        var entries: [Entry] = []
        var openComposerChats: [UUID?] = []
        var dismissedTurns: [UUID] = []
    }

    // MARK: - Static Variables

    static let shared = OrbitAskScratchpadStore()
    nonisolated static let defaultHeight: CGFloat = 220
    static let maxHeight: CGFloat = 720
    static let maxExportDimension: CGFloat = 1_600
    nonisolated static let maxExportBytes = 900_000
    private static let margin: CGFloat = 24
    private static let growthThreshold: CGFloat = 56
    private static let growthStep: CGFloat = 120
    private static let saveDebounce: Duration = .milliseconds(350)

    // MARK: - Variables

    @ObservationIgnored private let archive: OhmLocalArchive<PersistedState>
    @ObservationIgnored private var encodedDrawings: [Key: Data] = [:]
    @ObservationIgnored private var dirtyDrawings: Set<Key> = []
    @ObservationIgnored private var drawingRevisions: [Key: UInt64] = [:]
    @ObservationIgnored private var persistGeneration: UInt64 = 0
    @ObservationIgnored private var archiveNeedsSave = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private var drawings: [Key: PKDrawing] = [:]
    private var heights: [Key: CGFloat] = [:]
    private var openComposerChats: Set<UUID?> = []
    private var dismissedTurns: Set<UUID> = []

    // MARK: - Initializers

    init(archive: OhmLocalArchive<PersistedState> = OhmLocalArchive("Ask", "scratchpads.json")) {
        self.archive = archive
        guard let saved = archive.read() else { return }
        for entry in saved.entries {
            guard let drawing = try? PKDrawing(data: entry.drawing), !drawing.strokes.isEmpty else { continue }
            let key = Key(chatID: entry.chatID, turnID: entry.turnID)
            drawings[key] = drawing
            encodedDrawings[key] = entry.drawing
            heights[key] = min(Self.maxHeight, max(Self.defaultHeight, entry.height))
        }
        openComposerChats = Set(saved.openComposerChats)
        dismissedTurns = Set(saved.dismissedTurns)
    }

    // MARK: - Actions - State

    func drawing(for key: Key) -> PKDrawing { drawings[key] ?? PKDrawing() }
    func revision(for key: Key) -> UInt64 { drawingRevisions[key] ?? 0 }
    func height(for key: Key) -> CGFloat { heights[key] ?? Self.defaultHeight }
    func isComposerOpen(for chatID: UUID?) -> Bool { openComposerChats.contains(chatID) }
    func isTurnDismissed(_ turnID: UUID) -> Bool { dismissedTurns.contains(turnID) }
    @discardableResult
    func setDrawing(_ drawing: PKDrawing, for key: Key) -> UInt64 {
        if drawing.strokes.isEmpty {
            clear(key)
            return revision(for: key)
        }
        drawings[key] = drawing
        dirtyDrawings.insert(key)
        let next = (drawingRevisions[key] ?? 0) &+ 1
        drawingRevisions[key] = next
        let needed = drawing.bounds.maxY + Self.growthThreshold
        let current = heights[key] ?? Self.defaultHeight
        if needed > current { heights[key] = min(Self.maxHeight, max(current + Self.growthStep, needed)) }
        scheduleSave()
        return next
    }
    func clear(_ key: Key) {
        drawings.removeValue(forKey: key)
        encodedDrawings.removeValue(forKey: key)
        dirtyDrawings.remove(key)
        heights.removeValue(forKey: key)
        drawingRevisions[key] = (drawingRevisions[key] ?? 0) &+ 1
        scheduleSave()
    }
    func setComposerOpen(_ isOpen: Bool, for chatID: UUID?) {
        if isOpen { openComposerChats.insert(chatID) } else { openComposerChats.remove(chatID) }
        scheduleSave()
    }
    func dismissTurn(_ turnID: UUID) {
        dismissedTurns.insert(turnID)
        scheduleSave()
    }
    /// Moves any unsent strokes from an inline turn pad into the manual composer pad so only one pad shows.
    func adoptDrawing(from source: Key, to destination: Key) {
        guard source != destination, let sourceDrawing = drawings[source], !sourceDrawing.strokes.isEmpty else {
            return
        }
        if drawings[destination]?.strokes.isEmpty ?? true {
            drawings[destination] = sourceDrawing
            if let sourceData = encodedDrawings[source], !dirtyDrawings.contains(source) {
                encodedDrawings[destination] = sourceData
                dirtyDrawings.remove(destination)
            } else {
                dirtyDrawings.insert(destination)
            }
            drawingRevisions[destination] = (drawingRevisions[destination] ?? 0) &+ 1
            if let sourceHeight = heights[source] { heights[destination] = sourceHeight }
        }
        clear(source)
    }

    /// Synchronously persists any dirty drawings and waits for queued archive writes (used on app background/exit).
    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        persistGeneration &+= 1
        guard !dirtyDrawings.isEmpty || archiveNeedsSave else {
            archive.flush()
            return
        }
        for key in dirtyDrawings {
            if let drawing = drawings[key], !drawing.strokes.isEmpty {
                encodedDrawings[key] = drawing.dataRepresentation()
            } else {
                encodedDrawings.removeValue(forKey: key)
            }
        }
        dirtyDrawings.removeAll()
        archiveNeedsSave = false
        archive.write(currentPersistedState())
    }

    private func scheduleSave() {
        persistGeneration &+= 1
        archiveNeedsSave = true
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.saveDebounce) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.saveTask = nil
            await self.persistDirtyChanges()
        }
    }

    private func captureSaveSnapshot() -> (
        generation: UInt64,
        dirty: [(key: Key, revision: UInt64, data: @Sendable () -> Data?)],
        encoded: [Key: Data],
        heights: [Key: CGFloat],
        openComposerChats: [UUID?],
        dismissedTurns: [UUID]
    ) {
        let dirtySnapshot = dirtyDrawings.map { key -> (key: Key, revision: UInt64, data: @Sendable () -> Data?) in
            let drawing = drawings[key]
            let revision = drawingRevisions[key] ?? 0
            return (
                key: key,
                revision: revision,
                data: {
                    guard let drawing, !drawing.strokes.isEmpty else { return nil }
                    return drawing.dataRepresentation()
                }
            )
        }
        return (
            generation: persistGeneration,
            dirty: dirtySnapshot,
            encoded: encodedDrawings,
            heights: heights,
            openComposerChats: Array(openComposerChats),
            dismissedTurns: Array(dismissedTurns)
        )
    }

    private func persistDirtyChanges() async {
        let snapshot = captureSaveSnapshot()
        let encodedResults = await Task.detached(priority: .utility) {
            Self.encodeDirty(snapshot.dirty)
        }.value
        guard !Task.isCancelled, snapshot.generation == persistGeneration else { return }
        applyEncodedResults(encodedResults)
        archiveNeedsSave = false
        archive.writeSoon(currentPersistedState())
    }

    private func applyEncodedResults(_ results: [(key: Key, revision: UInt64, data: Data?)]) {
        for item in results where (drawingRevisions[item.key] ?? 0) == item.revision {
            if let data = item.data {
                encodedDrawings[item.key] = data
            } else {
                encodedDrawings.removeValue(forKey: item.key)
            }
            dirtyDrawings.remove(item.key)
        }
    }

    private func currentPersistedState() -> PersistedState {
        let entries = drawings.compactMap { key, drawing -> PersistedState.Entry? in
            guard !drawing.strokes.isEmpty, let data = encodedDrawings[key] else { return nil }
            return .init(
                chatID: key.chatID, turnID: key.turnID, drawing: data,
                height: heights[key] ?? Self.defaultHeight)
        }
        return .init(
            entries: entries, openComposerChats: Array(openComposerChats), dismissedTurns: Array(dismissedTurns))
    }

    nonisolated private static func encodeDirty(
        _ items: [(key: Key, revision: UInt64, data: @Sendable () -> Data?)]
    ) -> [(key: Key, revision: UInt64, data: Data?)] {
        items.map { ($0.key, $0.revision, $0.data()) }
    }

    // MARK: - Actions - Exporting

    /// Flushes unsent drawing state and renders a trimmed white-background image (<= 1,600 px, <= 900 KB) off main.
    func exportImage(for key: Key) async -> URL? {
        let drawing = drawing(for: key)
        guard !drawing.strokes.isEmpty, drawing.bounds.width > 0, drawing.bounds.height > 0 else { return nil }
        saveTask?.cancel()
        saveTask = nil
        persistGeneration &+= 1
        let snapshot = captureSaveSnapshot()
        let archive = self.archive
        let padded = drawing.bounds.insetBy(dx: -Self.margin, dy: -Self.margin)
        let crop = CGRect(
            origin: padded.origin, size: CGSize(width: max(32, padded.width), height: max(32, padded.height)))
        let scale = min(2.0, Self.maxExportDimension / max(crop.width, crop.height))
        let result = await Task.detached(priority: .userInitiated) {
            let encodedResults = Self.encodeDirty(snapshot.dirty)
            var mergedEncoded = snapshot.encoded
            for item in encodedResults {
                if let data = item.data {
                    mergedEncoded[item.key] = data
                } else {
                    mergedEncoded.removeValue(forKey: item.key)
                }
            }
            let entries = mergedEncoded.compactMap { entryKey, data -> PersistedState.Entry? in
                PersistedState.Entry(
                    chatID: entryKey.chatID, turnID: entryKey.turnID, drawing: data,
                    height: snapshot.heights[entryKey] ?? Self.defaultHeight)
            }
            archive.write(
                PersistedState(
                    entries: entries, openComposerChats: snapshot.openComposerChats,
                    dismissedTurns: snapshot.dismissedTurns))
            let url = Self.renderAndStageImage(drawing: drawing, crop: crop, scale: scale)
            return (url: url, encodedResults: encodedResults)
        }.value
        applyEncodedResults(result.encodedResults)
        return result.url
    }

    nonisolated private static func renderAndStageImage(drawing: PKDrawing, crop: CGRect, scale: CGFloat) -> URL? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let bounds = CGRect(origin: .zero, size: crop.size)
        let image = UIGraphicsImageRenderer(size: crop.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(bounds)
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                drawing.image(from: crop, scale: scale).draw(in: bounds)
            }
        }
        let encoded =
            image.pngData().flatMap { $0.count <= Self.maxExportBytes ? ($0, "png") : nil }
            ?? [0.82, 0.62, 0.45].lazy.compactMap { q -> (Data, String)? in
                guard let jpg = image.jpegData(compressionQuality: q), jpg.count <= Self.maxExportBytes else {
                    return nil
                }
                return (jpg, "jpg")
            }.first
        guard let (data, ext) = encoded else { return nil }
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let folder = caches.appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: "Handwriting.\(ext)")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            try? fm.removeItem(at: folder)
            return nil
        }
    }
}

/// Native PencilKit scratch pad card for iPad Ask chats. Always light paper with dark ink regardless of dark mode.
struct OrbitAskScratchpadView: View {
    // MARK: - Static Variables

    /// The room the system's drawing tools take at the bottom of the screen.
    static let toolsHeight: CGFloat = 140

    // MARK: - Variables

    let key: OrbitAskScratchpadStore.Key
    /// Where the drawing would go now, or nil while it can't be sent.
    let origin: MobileBrowserRootModel.AskOrigin?
    var onClose: (() -> Void)?
    /// Sends the rendered drawing where it was made, and answers false when the window no longer shows that.
    let onSend: (URL, MobileBrowserRootModel.AskOrigin) -> Bool
    @State private var store = OrbitAskScratchpadStore.shared
    @State private var canvasReference = CanvasBox()
    @State private var isExporting = false
    private var hasDrawing: Bool { !store.drawing(for: key).strokes.isEmpty }
    private var canvasHeight: CGFloat { store.height(for: key) }

    // MARK: - Body

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) {
            OrbitAskScratchpadCanvas(
                key: key,
                drawing: store.drawing(for: key),
                revision: store.revision(for: key),
                onDrawingChanged: { store.setDrawing($0, for: key) },
                box: canvasReference
            )
            .frame(height: canvasHeight).animation(OhmMotion.micro, value: canvasHeight)
            Divider()
            HStack(spacing: 8) {
                Button("Clear", systemImage: "trash") {
                    canvasReference.canvas?.drawing = PKDrawing()
                    store.clear(key)
                }
                .frame(width: 34, height: 34).contentShape(Circle()).disabled(!hasDrawing || isExporting)
                Spacer(minLength: 0)
                if let onClose {
                    Button("Close", systemImage: "xmark") {
                        canvasReference.putToolsAway()
                        onClose()
                    }
                    .frame(width: 34, height: 34).contentShape(Circle())
                }
                Button("Send", systemImage: "arrow.up") {
                    guard !isExporting, let origin else { return }
                    let expectedKey = key
                    let expectedRevision = store.revision(for: expectedKey)
                    isExporting = true
                    Task { @MainActor in
                        defer { isExporting = false }
                        guard let url = await store.exportImage(for: expectedKey) else { return }
                        // This view is as it was when the button was pressed, so only the model knows what shows now.
                        guard store.revision(for: expectedKey) == expectedRevision, onSend(url, origin) else {
                            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                            return
                        }
                        canvasReference.putToolsAway()
                    }
                }
                .font(.footnote.weight(.bold)).frame(width: 30, height: 30).foregroundStyle(.white)
                .background(Color.black.opacity(hasDrawing && origin != nil ? 1 : 0.25), in: .circle)
                .contentShape(.circle.inset(by: -7)).disabled(!hasDrawing || origin == nil || isExporting)
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.black.opacity(0.75))
            .padding(.horizontal, 10).padding(.vertical, 6).background(Color(white: 0.97))
        }
        .background(Color.white).clipShape(shape)
        .overlay { shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5) }
        .environment(\.colorScheme, .light).accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Scratch pad"))
    }
}

@MainActor
private final class CanvasBox {
    // MARK: - Variables

    weak var canvas: PKCanvasView?
    private lazy var toolPicker = PKToolPicker()

    // MARK: - Actions - Tools

    func showTools() {
        guard let canvas, canvas.window != nil else { return }
        toolPicker.addObserver(canvas)
        toolPicker.setVisible(true, forFirstResponder: canvas)
        if !canvas.isFirstResponder { canvas.becomeFirstResponder() }
    }

    /// The tools float over the window, and stay there when the canvas they are for goes first.
    func putToolsAway() {
        guard let canvas else { return }
        toolPicker.setVisible(false, forFirstResponder: canvas)
        toolPicker.removeObserver(canvas)
        canvas.resignFirstResponder()
    }
}

private struct OrbitAskScratchpadCanvas: UIViewRepresentable {
    // MARK: - Variables

    let key: OrbitAskScratchpadStore.Key
    let drawing: PKDrawing
    let revision: UInt64
    let onDrawingChanged: (PKDrawing) -> UInt64
    let box: CanvasBox

    // MARK: - Actions

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.delegate = context.coordinator
        canvas.drawingPolicy = .default
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.isOpaque = true
        canvas.isScrollEnabled = false
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        canvas.drawing = drawing
        canvas.showsVerticalScrollIndicator = false
        canvas.alwaysBounceVertical = false

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        canvas.addGestureRecognizer(tap)
        context.coordinator.loadedKey = key
        context.coordinator.lastStoreRevision = revision
        box.canvas = canvas
        DispatchQueue.main.async { [box] in box.showTools() }
        return canvas
    }
    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        box.canvas = canvas
        guard key != context.coordinator.loadedKey || revision != context.coordinator.lastStoreRevision else { return }
        context.coordinator.isUpdatingFromBinding = true
        canvas.drawing = drawing
        context.coordinator.loadedKey = key
        context.coordinator.lastStoreRevision = revision
        context.coordinator.isUpdatingFromBinding = false
    }
    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        coordinator.parent.box.putToolsAway()
    }

    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
        var parent: OrbitAskScratchpadCanvas
        var loadedKey: OrbitAskScratchpadStore.Key?
        var lastStoreRevision: UInt64 = 0
        var isUpdatingFromBinding = false
        init(parent: OrbitAskScratchpadCanvas) { self.parent = parent }
        @objc func handleTap(_ recognizer: UITapGestureRecognizer) { parent.box.showTools() }
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isUpdatingFromBinding else { return }
            lastStoreRevision = parent.onDrawingChanged(canvasView.drawing)
        }
        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { parent.box.showTools() }
    }
}
