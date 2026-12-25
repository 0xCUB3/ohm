import SwiftUI
import UIKit

/// iOS and iPadOS interactive surface for `OrbitAskTakeoverView`: draws the
/// remote page and translates taps, drags, two-finger scroll, pinch zoom, and
/// software keyboard input into takeover events.
struct OrbitAskTakeoverSurface: UIViewRepresentable {
    // MARK: - Static Variables

    static let background = Color(uiColor: .systemBackground)

    // MARK: - Variables

    let image: CGImage
    @Binding var wantsKeyboard: Bool
    @Binding var zoomScale: CGFloat
    @Binding var lastZoomScale: CGFloat
    let onInput: (AskTakeoverInput) -> Void
    let onEscape: () -> Void

    // MARK: - Actions - UIViewRepresentable

    func makeUIView(context: Context) -> TakeoverUIView {
        let view = TakeoverUIView()
        view.onInput = onInput
        view.onKeyboardDismissed = { wantsKeyboard = false }
        view.update(image: image, zoomScale: zoomScale)
        return view
    }

    func updateUIView(_ uiView: TakeoverUIView, context: Context) {
        uiView.onInput = onInput
        uiView.onKeyboardDismissed = { wantsKeyboard = false }
        uiView.update(image: image, zoomScale: zoomScale)
        if wantsKeyboard, !uiView.isFirstResponder {
            uiView.becomeFirstResponder()
        } else if !wantsKeyboard, uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }
}

final class TakeoverUIView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    // MARK: - Variables

    var onInput: ((AskTakeoverInput) -> Void)?
    var onKeyboardDismissed: (() -> Void)?

    private let imageView = UIImageView()
    private var currentZoom: CGFloat = 1.0
    private var lastPanTranslation: CGPoint = .zero
    private var isDraggingPointer = false

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none

    // MARK: - Initializers

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        addSubview(imageView)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        singleTap.require(toFail: doubleTap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        let oneFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleOneFingerDrag(_:)))
        oneFingerPan.minimumNumberOfTouches = 1
        oneFingerPan.maximumNumberOfTouches = 1

        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerScroll(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.delegate = self

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self

        addGestureRecognizer(singleTap)
        addGestureRecognizer(doubleTap)
        addGestureRecognizer(longPress)
        addGestureRecognizer(oneFingerPan)
        addGestureRecognizer(twoFingerPan)
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.bounds = bounds
        imageView.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    // MARK: - Actions - Rendering

    func update(image: CGImage, zoomScale: CGFloat) {
        imageView.image = UIImage(cgImage: image)
        if abs(zoomScale - currentZoom) > 0.01 {
            currentZoom = max(1.0, min(3.5, zoomScale))
            imageView.transform = CGAffineTransform(scaleX: currentZoom, y: currentZoom)
        }
    }

    // MARK: - Actions - UIKeyInput

    func insertText(_ text: String) {
        if text == "\n" {
            onInput?(AskTakeoverInput(kind: .keyDown, keyCode: 36))
            onInput?(AskTakeoverInput(kind: .keyUp, keyCode: 36))
        } else {
            onInput?(AskTakeoverInput(kind: .text, text: text))
        }
    }

    func deleteBackward() {
        onInput?(AskTakeoverInput(kind: .keyDown, keyCode: 51))
        onInput?(AskTakeoverInput(kind: .keyUp, keyCode: 51))
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onKeyboardDismissed?() }
        return ok
    }

    // MARK: - Actions - Gestures

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let (u, v) = normalizedPoint(from: gesture.location(in: imageView)) else { return }
        onInput?(AskTakeoverInput(kind: .pointerDown, u: u, v: v, button: 0, clickCount: 1))
        onInput?(AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: 0, clickCount: 1))
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard let (u, v) = normalizedPoint(from: gesture.location(in: imageView)) else { return }
        onInput?(AskTakeoverInput(kind: .pointerDown, u: u, v: v, button: 0, clickCount: 2))
        onInput?(AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: 0, clickCount: 2))
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
            let (u, v) = normalizedPoint(from: gesture.location(in: imageView))
        else { return }
        onInput?(AskTakeoverInput(kind: .pointerDown, u: u, v: v, button: 1, clickCount: 1))
        onInput?(AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: 1, clickCount: 1))
    }

    @objc private func handleOneFingerDrag(_ gesture: UIPanGestureRecognizer) {
        guard let (u, v) = normalizedPoint(from: gesture.location(in: imageView)) else { return }
        switch gesture.state {
        case .began:
            isDraggingPointer = true
            onInput?(AskTakeoverInput(kind: .pointerDown, u: u, v: v, button: 0, clickCount: 1))
        case .changed where isDraggingPointer:
            onInput?(AskTakeoverInput(kind: .pointerMove, u: u, v: v, button: 0))
        case .ended, .cancelled, .failed:
            if isDraggingPointer {
                isDraggingPointer = false
                onInput?(AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: 0, clickCount: 1))
            }
        default:
            break
        }
    }

    @objc private func handleTwoFingerScroll(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            lastPanTranslation = translation
        case .changed:
            let dx = Double(translation.x - lastPanTranslation.x) * 1.5
            let dy = Double(translation.y - lastPanTranslation.y) * 1.5
            lastPanTranslation = translation
            onInput?(AskTakeoverInput(kind: .scroll, deltaX: dx, deltaY: dy))
        default:
            lastPanTranslation = .zero
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .changed {
            let next = max(1.0, min(3.5, currentZoom * gesture.scale))
            gesture.scale = 1.0
            currentZoom = next
            imageView.transform = CGAffineTransform(scaleX: next, y: next)
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    private func normalizedPoint(from pointInImageView: CGPoint) -> (Double, Double)? {
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return nil }
        let viewSize = imageView.bounds.size
        let scale = min(viewSize.width / image.size.width, viewSize.height / image.size.height)
        let renderedW = image.size.width * scale
        let renderedH = image.size.height * scale
        let originX = (viewSize.width - renderedW) / 2
        let originY = (viewSize.height - renderedH) / 2
        let rect = CGRect(x: originX, y: originY, width: renderedW, height: renderedH)
        guard rect.width > 0, rect.height > 0, rect.contains(pointInImageView) else { return nil }
        return (
            Double((pointInImageView.x - rect.minX) / rect.width),
            Double((pointInImageView.y - rect.minY) / rect.height)
        )
    }
}
