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
    static let defaultHeight: CGFloat = 220
    static let maxHeight: CGFloat = 720
    static let maxExportDimension: CGFloat = 1_600
    static let maxExportBytes = 900_000
    private static let margin: CGFloat = 24
    private static let growthThreshold: CGFloat = 56
    private static let growthStep: CGFloat = 120

    // MARK: - Variables

    @ObservationIgnored private let archive: OhmLocalArchive<PersistedState>
    @ObservationIgnored private var isDirty = false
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
            heights[key] = min(Self.maxHeight, max(Self.defaultHeight, entry.height))
        }
        openComposerChats = Set(saved.openComposerChats)
        dismissedTurns = Set(saved.dismissedTurns)
    }

    // MARK: - Actions - State

    func drawing(for key: Key) -> PKDrawing { drawings[key] ?? PKDrawing() }
    func height(for key: Key) -> CGFloat { heights[key] ?? Self.defaultHeight }
    func isComposerOpen(for chatID: UUID?) -> Bool { openComposerChats.contains(chatID) }
    func isTurnDismissed(_ turnID: UUID) -> Bool { dismissedTurns.contains(turnID) }
    func setDrawing(_ drawing: PKDrawing, for key: Key) {
        if drawing.strokes.isEmpty { return clear(key) }
        drawings[key] = drawing
        let needed = drawing.bounds.maxY + Self.growthThreshold
        let current = heights[key] ?? Self.defaultHeight
        if needed > current { heights[key] = min(Self.maxHeight, max(current + Self.growthStep, needed)) }
        saveSoon()
    }
    func clear(_ key: Key) {
        drawings.removeValue(forKey: key)
        heights.removeValue(forKey: key)
        saveSoon()
    }
    func setComposerOpen(_ isOpen: Bool, for chatID: UUID?) {
        if isOpen { openComposerChats.insert(chatID) } else { openComposerChats.remove(chatID) }
        saveSoon()
    }
    func dismissTurn(_ turnID: UUID) {
        dismissedTurns.insert(turnID)
        saveSoon()
    }
    /// Moves any unsent strokes from an inline turn pad into the manual composer pad so only one pad shows.
    func adoptDrawing(from source: Key, to destination: Key) {
        guard source != destination, let sourceDrawing = drawings[source], !sourceDrawing.strokes.isEmpty else {
            return
        }
        if drawings[destination]?.strokes.isEmpty ?? true {
            drawings[destination] = sourceDrawing
            if let sourceHeight = heights[source] { heights[destination] = sourceHeight }
        }
        clear(source)
    }
    func saveNow() {
        guard isDirty else { return }
        saveSoon()
        archive.flush()
    }
    private func saveSoon() {
        isDirty = true
        let entries = drawings.compactMap { key, drawing -> PersistedState.Entry? in
            guard !drawing.strokes.isEmpty else { return nil }
            return .init(
                chatID: key.chatID, turnID: key.turnID, drawing: drawing.dataRepresentation(),
                height: heights[key] ?? Self.defaultHeight)
        }
        archive.writeSoon(
            .init(entries: entries, openComposerChats: Array(openComposerChats), dismissedTurns: Array(dismissedTurns)))
        isDirty = false
    }

    // MARK: - Actions - Exporting

    /// Renders a trimmed white-background image (<= 1,600 px, <= 900 KB) into the caches folder.
    func exportImage(for key: Key) -> URL? {
        let drawing = drawing(for: key)
        guard !drawing.strokes.isEmpty, drawing.bounds.width > 0, drawing.bounds.height > 0 else { return nil }
        let padded = drawing.bounds.insetBy(dx: -Self.margin, dy: -Self.margin)
        let crop = CGRect(
            origin: padded.origin, size: CGSize(width: max(32, padded.width), height: max(32, padded.height)))
        let scale = min(2.0, Self.maxExportDimension / max(crop.width, crop.height))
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
    var canSend = true
    var onClose: (() -> Void)?
    let onSend: (URL) -> Void
    @State private var store = OrbitAskScratchpadStore.shared
    @State private var canvasReference = CanvasBox()
    private var hasDrawing: Bool { !store.drawing(for: key).strokes.isEmpty }
    private var canvasHeight: CGFloat { store.height(for: key) }

    // MARK: - Body

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) {
            OrbitAskScratchpadCanvas(
                drawing: Binding(get: { store.drawing(for: key) }, set: { store.setDrawing($0, for: key) }),
                box: canvasReference
            )
            .frame(height: canvasHeight).animation(OhmMotion.micro, value: canvasHeight)
            Divider()
            HStack(spacing: 8) {
                Button("Clear", systemImage: "trash") {
                    canvasReference.canvas?.drawing = PKDrawing()
                    store.clear(key)
                }
                .frame(width: 34, height: 34).contentShape(Circle()).disabled(!hasDrawing)
                Spacer(minLength: 0)
                if let onClose {
                    Button("Close", systemImage: "xmark") {
                        canvasReference.putToolsAway()
                        onClose()
                    }
                    .frame(width: 34, height: 34).contentShape(Circle())
                }
                Button("Send", systemImage: "arrow.up") {
                    guard let url = store.exportImage(for: key) else { return }
                    canvasReference.putToolsAway()
                    onSend(url)
                }
                .font(.footnote.weight(.bold)).frame(width: 30, height: 30).foregroundStyle(.white)
                .background(Color.black.opacity(hasDrawing && canSend ? 1 : 0.25), in: .circle)
                .contentShape(.circle.inset(by: -7)).disabled(!hasDrawing || !canSend)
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

    @Binding var drawing: PKDrawing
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
        context.coordinator.lastDrawingData = drawing.dataRepresentation()
        box.canvas = canvas
        DispatchQueue.main.async { [box] in box.showTools() }
        return canvas
    }
    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        box.canvas = canvas
        let incoming = drawing.dataRepresentation()
        guard incoming != context.coordinator.lastDrawingData else { return }
        context.coordinator.isUpdatingFromBinding = true
        canvas.drawing = drawing
        context.coordinator.lastDrawingData = incoming
        context.coordinator.isUpdatingFromBinding = false
    }
    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        coordinator.parent.box.putToolsAway()
    }

    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
        var parent: OrbitAskScratchpadCanvas
        var lastDrawingData = Data()
        var isUpdatingFromBinding = false
        init(parent: OrbitAskScratchpadCanvas) { self.parent = parent }
        @objc func handleTap(_ recognizer: UITapGestureRecognizer) { parent.box.showTools() }
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isUpdatingFromBinding else { return }
            lastDrawingData = canvasView.drawing.dataRepresentation()
            parent.drawing = canvasView.drawing
        }
        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { parent.box.showTools() }
    }
}
