import Observation
import PencilKit
import SwiftUI
import UIKit

/// Keeps unsent iPad scratch pad drawings in memory while the app runs so leaving and returning to a chat preserves work.
@Observable
@MainActor
final class OrbitAskScratchpadStore {
    // MARK: - Types

    struct Key: Hashable {
        let chatID: UUID?
        /// Nil for the manual composer scratch pad; set to the turn ID for a reply's inline pad.
        let turnID: UUID?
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

    private var drawings: [Key: PKDrawing] = [:]
    private var heights: [Key: CGFloat] = [:]
    private var openComposerChats: Set<UUID?> = []

    // MARK: - Actions - State

    func drawing(for key: Key) -> PKDrawing {
        drawings[key] ?? PKDrawing()
    }

    func setDrawing(_ drawing: PKDrawing, for key: Key) {
        if drawing.strokes.isEmpty {
            drawings.removeValue(forKey: key)
            heights.removeValue(forKey: key)
        } else {
            drawings[key] = drawing
            let needed = drawing.bounds.maxY + Self.growthThreshold
            let current = heights[key] ?? Self.defaultHeight
            if needed > current {
                heights[key] = min(Self.maxHeight, max(current + Self.growthStep, needed))
            }
        }
    }

    func height(for key: Key) -> CGFloat {
        heights[key] ?? Self.defaultHeight
    }

    func clear(_ key: Key) {
        drawings.removeValue(forKey: key)
        heights.removeValue(forKey: key)
    }

    func isComposerOpen(for chatID: UUID?) -> Bool {
        openComposerChats.contains(chatID)
    }

    func setComposerOpen(_ isOpen: Bool, for chatID: UUID?) {
        if isOpen {
            openComposerChats.insert(chatID)
        } else {
            openComposerChats.remove(chatID)
        }
    }

    func toggleComposer(for chatID: UUID?) {
        setComposerOpen(!isComposerOpen(for: chatID), for: chatID)
    }

    // MARK: - Actions - Exporting

    /// Renders the drawing to a white-background, black-ink image trimmed with a margin, at most 1,600 px on the
    /// long side and under 1 MB, saved in the app's caches folder for thumbnails and upload.
    func exportImage(for key: Key) -> URL? {
        let drawing = drawing(for: key)
        guard !drawing.strokes.isEmpty else { return nil }
        let rawBounds = drawing.bounds
        guard rawBounds.width > 0, rawBounds.height > 0 else { return nil }
        let padded = rawBounds.insetBy(dx: -Self.margin, dy: -Self.margin)
        let crop = CGRect(
            origin: padded.origin,
            size: CGSize(width: max(32, padded.width), height: max(32, padded.height)))
        let longSide = max(crop.width, crop.height)
        let scale = min(2.0, Self.maxExportDimension / longSide)

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: crop.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: crop.size))
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                let rendered = drawing.image(from: crop, scale: scale)
                rendered.draw(in: CGRect(origin: .zero, size: crop.size))
            }
        }

        let (data, ext): (Data, String)
        if let png = image.pngData(), png.count <= Self.maxExportBytes {
            (data, ext) = (png, "png")
        } else if let jpg = image.jpegData(compressionQuality: 0.82), jpg.count <= Self.maxExportBytes {
            (data, ext) = (jpg, "jpg")
        } else if let jpg = image.jpegData(compressionQuality: 0.62), jpg.count <= Self.maxExportBytes {
            (data, ext) = (jpg, "jpg")
        } else if let jpg = image.jpegData(compressionQuality: 0.45), jpg.count <= Self.maxExportBytes {
            (data, ext) = (jpg, "jpg")
        } else {
            return nil
        }

        let caches =
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = caches.appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: "Handwriting.\(ext)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }
}

/// Native PencilKit scratch pad card for iPad Ask chats. Always light paper with dark ink regardless of dark mode.
struct OrbitAskScratchpadView: View {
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
                drawing: Binding(
                    get: { store.drawing(for: key) },
                    set: { store.setDrawing($0, for: key) }),
                box: canvasReference
            )
            .frame(height: canvasHeight)
            .animation(.smooth(duration: 0.2), value: canvasHeight)

            Divider()

            HStack(spacing: 8) {
                Button("Undo", systemImage: "arrow.uturn.backward") {
                    canvasReference.canvas?.undoManager?.undo()
                }
                .labelStyle(.iconOnly)
                .frame(width: 34, height: 34)
                .contentShape(Circle())
                .disabled(!canvasReference.canUndo)

                Button("Clear", systemImage: "trash") {
                    canvasReference.clear()
                    store.clear(key)
                }
                .labelStyle(.iconOnly)
                .frame(width: 34, height: 34)
                .contentShape(Circle())
                .disabled(!hasDrawing)

                Spacer(minLength: 0)

                if let onClose {
                    Button("Close", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }

                Button("Send", systemImage: "arrow.up") {
                    guard let url = store.exportImage(for: key) else { return }
                    canvasReference.canvas?.resignFirstResponder()
                    onSend(url)
                }
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.bold))
                .frame(width: 30, height: 30)
                .foregroundStyle(.white)
                .background(Color.black.opacity(hasDrawing && canSend ? 1 : 0.25), in: .circle)
                .contentShape(.circle.inset(by: -7))
                .disabled(!hasDrawing || !canSend)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.black.opacity(0.75))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(white: 0.97))
        }
        .background(Color.white)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5) }
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Scratch pad"))
    }
}

@Observable
@MainActor
private final class CanvasBox {
    @ObservationIgnored weak var canvas: PKCanvasView?
    var canUndo = false

    func refreshUndo() {
        canUndo = canvas?.undoManager?.canUndo == true
    }

    func clear() {
        guard let canvas else { return }
        canvas.drawing = PKDrawing()
        refreshUndo()
    }
}

private struct OrbitAskScratchpadCanvas: UIViewRepresentable {
    // MARK: - Variables

    @Binding var drawing: PKDrawing
    let box: CanvasBox

    // MARK: - Actions

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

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

        let picker = PKToolPicker()
        picker.addObserver(canvas)
        picker.setVisible(true, forFirstResponder: canvas)
        context.coordinator.toolPicker = picker
        context.coordinator.lastDrawingData = drawing.dataRepresentation()
        box.canvas = canvas
        box.refreshUndo()
        DispatchQueue.main.async {
            canvas.becomeFirstResponder()
        }
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        box.canvas = canvas
        let incoming = drawing.dataRepresentation()
        if incoming != context.coordinator.lastDrawingData {
            context.coordinator.isUpdatingFromBinding = true
            canvas.drawing = drawing
            context.coordinator.lastDrawingData = incoming
            context.coordinator.isUpdatingFromBinding = false
            box.refreshUndo()
        }
    }

    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
        var parent: OrbitAskScratchpadCanvas
        var toolPicker: PKToolPicker?
        var lastDrawingData = Data()
        var isUpdatingFromBinding = false

        init(parent: OrbitAskScratchpadCanvas) {
            self.parent = parent
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let canvas = recognizer.view as? PKCanvasView else { return }
            if !canvas.isFirstResponder {
                canvas.becomeFirstResponder()
            }
            toolPicker?.setVisible(true, forFirstResponder: canvas)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isUpdatingFromBinding else { return }
            lastDrawingData = canvasView.drawing.dataRepresentation()
            parent.drawing = canvasView.drawing
            parent.box.refreshUndo()
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            if !canvasView.isFirstResponder {
                canvasView.becomeFirstResponder()
            }
            toolPicker?.setVisible(true, forFirstResponder: canvasView)
        }
    }
}
