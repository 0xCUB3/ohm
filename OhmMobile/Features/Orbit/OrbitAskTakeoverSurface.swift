// Velocity-sensitive pointer acceleration curve adapted from Reflex (Copyright (c) 2026 Tom Nguyen, MIT).
import OhmDeviceLink
import SwiftUI
import UIKit

/// The iPhone's and iPad's side of the live viewer: holds the picture, zooms and moves it here, and turns taps, drags,
/// scrolling and the keyboard into input for the other Mac.
struct OrbitAskTakeoverSurface: UIViewRepresentable {
    // MARK: - Variables

    let controller: AskTakeoverController
    let passwords: OrbitLivePasswords?
    let state: OrbitLiveSurfaceState
    @Binding var wantsKeyboard: Bool
    @Binding var zoomMode: OrbitLiveCanvas.ZoomMode
    var fullScreenToggle: Int = 0
    let onTopEdge: (Bool) -> Void
    let onTap: () -> Void
    let onEscape: () -> Void

    // MARK: - Actions - UIViewRepresentable

    func makeUIView(context: Context) -> TakeoverUIView { TakeoverUIView(controller: controller) }

    static func dismantleUIView(_ view: TakeoverUIView, coordinator: Void) {
        view.releaseKeyboard()
    }

    func updateUIView(_ view: TakeoverUIView, context: Context) {
        view.onTap = onTap
        view.onKeyboardDismissed = { if wantsKeyboard { wantsKeyboard = false } }
        view.onZoomed = { zoomMode = $0 }
        let logins = passwords?.logins(for: state.fieldKind) ?? []
        view.update(state, zoom: zoomMode, passwords: passwords, logins: logins)
        view.updateKeyboard(isShown: wantsKeyboard)
    }
}

/// Real `UITextField` backing remote typing so iOS gets native `textContentType`, hardware key forwarding, and local
/// secure dots (`••••`) for password fields without ever keeping or logging secrets.
private final class TakeoverInputField: UITextField {
    var onDeleteWhenEmpty: (() -> Void)?
    var onPressesBegan: ((Set<UIPress>, UIPressesEvent?) -> Void)?
    var onPressesEnded: ((Set<UIPress>, UIPressesEvent?) -> Void)?
    var onPressesCancelled: ((Set<UIPress>, UIPressesEvent?) -> Void)?

    private let hiddenInput = UIView()
    var showsSoftKeyboard = false {
        didSet {
            guard showsSoftKeyboard != oldValue else { return }
            if isFirstResponder { reloadInputViews() }
        }
    }

    override var inputView: UIView? {
        get { showsSoftKeyboard ? nil : hiddenInput }
        set {}
    }

    override func deleteBackward() {
        let wasEmpty = (text ?? "").isEmpty
        super.deleteBackward()
        if wasEmpty { onDeleteWhenEmpty?() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let onPressesBegan {
            onPressesBegan(presses, event)
        } else {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        onPressesEnded?(presses, event)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        onPressesCancelled?(presses, event)
        super.pressesCancelled(presses, with: event)
    }
}

final class TakeoverUIView: UIView, UITextFieldDelegate, UIGestureRecognizerDelegate {
    // MARK: - Static Variables

    private static let returnKeyCode: UInt16 = 36
    private static let deleteKeyCode: UInt16 = 51
    private static let escapeKeyCode: UInt16 = 53
    /// The Mac's codes for the keys that type nothing, which always go over as keys.
    private static let specialKeys: [UIKeyboardHIDUsage: UInt16] = [
        .keyboardTab: 48, .keyboardEscape: escapeKeyCode, .keyboardDeleteForward: 117,
        .keyboardHome: 115, .keyboardEnd: 119, .keyboardPageUp: 116, .keyboardPageDown: 121,
        .keyboardLeftArrow: 123, .keyboardRightArrow: 124, .keyboardDownArrow: 125, .keyboardUpArrow: 126,
        .keyboardF1: 122, .keyboardF2: 120, .keyboardF3: 99, .keyboardF4: 118, .keyboardF5: 96, .keyboardF6: 97,
        .keyboardF7: 98, .keyboardF8: 100, .keyboardF9: 101, .keyboardF10: 109, .keyboardF11: 103, .keyboardF12: 111,
    ]
    /// Those the system types itself, until a modifier makes something else of them.
    private static let editingKeys: [UIKeyboardHIDUsage: UInt16] = [
        .keyboardReturnOrEnter: returnKeyCode, .keypadEnter: 76, .keyboardDeleteOrBackspace: deleteKeyCode,
    ]
    /// Those that type a character, by their place on the keyboard. They go over as keys only in a shortcut.
    private static let characterKeys: [UIKeyboardHIDUsage: UInt16] = [
        .keyboardA: 0, .keyboardB: 11, .keyboardC: 8, .keyboardD: 2, .keyboardE: 14, .keyboardF: 3, .keyboardG: 5,
        .keyboardH: 4, .keyboardI: 34, .keyboardJ: 38, .keyboardK: 40, .keyboardL: 37, .keyboardM: 46, .keyboardN: 45,
        .keyboardO: 31, .keyboardP: 35, .keyboardQ: 12, .keyboardR: 15, .keyboardS: 1, .keyboardT: 17, .keyboardU: 32,
        .keyboardV: 9, .keyboardW: 13, .keyboardX: 7, .keyboardY: 16, .keyboardZ: 6,
        .keyboard1: 18, .keyboard2: 19, .keyboard3: 20, .keyboard4: 21, .keyboard5: 23, .keyboard6: 22, .keyboard7: 26,
        .keyboard8: 28, .keyboard9: 25, .keyboard0: 29,
        .keyboardHyphen: 27, .keyboardEqualSign: 24, .keyboardOpenBracket: 33, .keyboardCloseBracket: 30,
        .keyboardBackslash: 42, .keyboardNonUSBackslash: 10, .keyboardSemicolon: 41, .keyboardQuote: 39,
        .keyboardGraveAccentAndTilde: 50, .keyboardComma: 43, .keyboardPeriod: 47, .keyboardSlash: 44,
        .keyboardSpacebar: 49,
    ]
    private static let shortcutModifiers: UIKeyModifierFlags = [.command, .control]
    private static let doubleTapTime: TimeInterval = 0.35
    private static let doubleTapDistance: CGFloat = 24
    private static let scrollSpeed: CGFloat = 1.5
    private static let zoomTime: TimeInterval = 0.3

    // MARK: - Variables

    var onTap: (() -> Void)?
    var onKeyboardDismissed: (() -> Void)?
    /// Called once the picture is zoomed here, by hand or for a field.
    var onZoomed: ((OrbitLiveCanvas.ZoomMode) -> Void)?

    private let controller: AskTakeoverController
    private var state: OrbitLiveSurfaceState?
    private var canvas = OrbitLiveCanvas()
    private var zoom = OrbitLiveCanvas.ZoomMode.fit
    /// The zoom the view around this last asked for, which only counts as news once it changes.
    private var askedZoom = OrbitLiveCanvas.ZoomMode.fit
    /// Where the last tap was on the picture, for a Mac that doesn't say where its field is.
    private var tappedAt: CGPoint?
    private var isPinching = false
    private var localScroll = false
    private var lastTap: (time: TimeInterval, place: CGPoint)?
    private let drag = UIPanGestureRecognizer()
    private var touchedAt = CGPoint.zero
    private var isFinger = false
    /// Whether the drag under way moves the picture here, as it does for its whole length.
    private var dragsPicture = false
    /// Local relative cursor in normalized `[0, 1]` coordinates for touchpad mode.
    private var touchpadCursor = CGPoint(x: 0.5, y: 0.5)
    private var dragLocked = false
    private var lastDragTime: TimeInterval = 0
    private var lastDragPlace = CGPoint.zero
    private let cursorLayer = CAShapeLayer()
    private var keyboardCovered: CGFloat = 0
    private var showsKeyboard = false
    private let inputField = TakeoverInputField()
    private let secureBar = UIView()
    private let secureBlur = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let secureLock = UIImageView(image: UIImage(systemName: "lock.fill"))
    private var secureBarBottom: NSLayoutConstraint?
    private var autofillBar: UIView?
    private var autofillBarBottom: NSLayoutConstraint?
    private var assistantGroup: UIBarButtonItemGroup?
    private var blockedNotice: UIView?
    private var offeredOrigin: String?
    private var offeredKind: TakeoverFieldKind?
    private var offeredLogins: [OrbitLivePasswords.Login] = []
    private var fillTask: Task<Void, Never>?
    private var repeating: (keyCode: UInt16, task: Task<Void, Never>)?
    private var isFieldFocused: Bool { inputField.isFirstResponder }

    override var canBecomeFirstResponder: Bool { false }

    // MARK: - Initializers

    init(controller: AskTakeoverController) {
        self.controller = controller
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        clipsToBounds = true
        layer.addSublayer(controller.picture.layer)
        isAccessibilityElement = true
        accessibilityTraits = [.image, .allowsDirectInteraction]

        configureInputField()

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(rightClicked))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let secondaryTap = UITapGestureRecognizer(target: self, action: #selector(pressedLong))
        secondaryTap.buttonMaskRequired = .secondary
        // The mask says nothing about a finger, whose every tap would count.
        secondaryTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(pressedLong))
        longPress.minimumPressDuration = 0.35
        drag.addTarget(self, action: #selector(dragged))
        drag.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        (scroll.minimumNumberOfTouches, scroll.maximumNumberOfTouches) = (2, 2)
        scroll.allowedScrollTypesMask = .all
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for recognizer in [drag, scroll, pinch] { recognizer.delegate = self }
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
        for recognizer in [tap, twoFingerTap, secondaryTap, longPress, drag, scroll, pinch, hover] {
            addGestureRecognizer(recognizer)
        }
        configureCursorLayer()
        NotificationCenter.default.addObserver(
            self, selector: #selector(textDidChange), name: UITextField.textDidChangeNotification, object: inputField)
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(keyboardMoved), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions - Layout

    func update(
        _ state: OrbitLiveSurfaceState, zoom asked: OrbitLiveCanvas.ZoomMode,
        passwords: OrbitLivePasswords? = nil, logins: [OrbitLivePasswords.Login] = []
    ) {
        let field = self.state?.field
        let previousKind = self.state?.fieldKind
        self.state = state
        accessibilityLabel =
            state.deviceName.map { String(localized: "\($0) on \(state.mac)") }
            ?? String(localized: "\(state.mac)’s screen")
        canvas.picture = state.picture
        measure()
        let isAsked = asked != askedZoom && asked != zoom
        askedZoom = asked
        if isAsked { zoom = asked }
        // The next field, as after Tab. One the person moved away from by hand stays where they left it.
        let isNextField = zoom == .typing && state.field != nil && state.field != field
        if isNextField { showField() } else { showWhole() }
        if state.fieldKind != previousKind { applyFieldConfiguration(for: state.fieldKind) }
        updateAutofill(passwords: passwords, logins: logins)
        updateSecureBarVisibility()
        updateBlockedNotice()
        place(over: isAsked || isNextField ? Self.zoomTime : 0)
    }

    /// Keeps a picture that isn't zoomed by hand at the size it is shown at, whatever changed around it.
    private func showWhole() {
        guard !isPinching else { return }
        switch zoom {
        case .fit: canvas.show(at: 1)
        case .actual:
            let actual = (state?.remote.width ?? 0) / max(1, canvas.fitted.width)
            canvas.show(at: min(OrbitLiveCanvas.zooms.upperBound, max(1, actual)))
        case .manual, .typing: break
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    private func measure() {
        canvas.view = bounds.size
        let controls = state?.controlsHeight ?? 0
        canvas.cover.top = controls > 0 ? safeAreaInsets.top + controls : 0
    }

    private func place(over duration: TimeInterval = 0) {
        guard !bounds.isEmpty else { return }
        measure()
        canvas.settle()
        controller.picture.place(in: canvas.rect, over: UIAccessibility.isReduceMotionEnabled ? 0 : duration)
        placeCursorLayer()
        placeBlockedNotice()
        guard !isPinching else { return }
        controller.setViewport(canvas.pixelSize(scale: traitCollection.displayScale))
    }

    private func configureCursorLayer() {
        let path = UIBezierPath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 0, y: 17))
        path.addLine(to: CGPoint(x: 4.5, y: 13))
        path.addLine(to: CGPoint(x: 8, y: 19))
        path.addLine(to: CGPoint(x: 10.5, y: 17.8))
        path.addLine(to: CGPoint(x: 7, y: 12))
        path.addLine(to: CGPoint(x: 12.5, y: 12))
        path.close()
        cursorLayer.path = path.cgPath
        cursorLayer.fillColor = UIColor.black.cgColor
        cursorLayer.strokeColor = UIColor.white.cgColor
        cursorLayer.lineWidth = 1.4
        cursorLayer.lineJoin = .round
        cursorLayer.shadowColor = UIColor.black.cgColor
        cursorLayer.shadowOpacity = 0.45
        cursorLayer.shadowRadius = 2
        cursorLayer.shadowOffset = CGSize(width: 0, height: 1)
        cursorLayer.isHidden = true
        layer.addSublayer(cursorLayer)
    }

    private var usesTouchpad: Bool {
        state?.touchMode == .touchpad && state?.acceptsInput == true && state?.deviceName == nil
    }

    private func placeCursorLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let visible = usesTouchpad && state?.hasPicture == true
        cursorLayer.isHidden = !visible
        if visible {
            let pic = canvas.rect
            cursorLayer.position = CGPoint(
                x: pic.minX + touchpadCursor.x * pic.width,
                y: pic.minY + touchpadCursor.y * pic.height)
            cursorLayer.strokeColor = (dragLocked ? UIColor.systemBlue : UIColor.white).cgColor
        }
        CATransaction.commit()
    }

    /// Velocity-sensitive S-curve pointer gain (adapted from Reflex, MIT).
    private static func scaledDelta(_ delta: CGSize, velocity: CGFloat) -> CGSize {
        let gain: CGFloat
        if velocity <= 120 {
            gain = 0.65
        } else if velocity >= 600 {
            gain = 2.4
        } else {
            let t = (velocity - 120) / (600 - 120)
            gain = 0.65 + (2.4 - 0.65) * (t * t * (3 - 2 * t))
        }
        return CGSize(width: delta.width * gain, height: delta.height * gain)
    }

    // MARK: - Actions - Keyboard

    private func configureInputField() {
        inputField.delegate = self
        inputField.autocorrectionType = .no
        inputField.autocapitalizationType = .none
        inputField.smartQuotesType = .no
        inputField.smartDashesType = .no
        inputField.smartInsertDeleteType = .no
        inputField.spellCheckingType = .no
        inputField.inlinePredictionType = .no
        inputField.returnKeyType = .default
        inputField.textColor = .label
        inputField.tintColor = .tintColor
        inputField.font = .preferredFont(forTextStyle: .body)
        inputField.placeholder = String(localized: "Password")
        inputField.accessibilityIdentifier = "orbit-live-secure-field"
        inputField.onDeleteWhenEmpty = { [weak self] in self?.press(Self.deleteKeyCode) }
        inputField.onPressesBegan = { [weak self] presses, event in
            self?.handlePressesBegan(presses, with: event)
        }
        inputField.onPressesEnded = { [weak self] presses, _ in self?.release(presses) }
        inputField.onPressesCancelled = { [weak self] presses, _ in self?.release(presses) }

        secureLock.tintColor = .secondaryLabel
        secureLock.contentMode = .scaleAspectFit
        secureLock.setContentHuggingPriority(.required, for: .horizontal)
        secureLock.translatesAutoresizingMaskIntoConstraints = false
        inputField.translatesAutoresizingMaskIntoConstraints = false

        secureBlur.layer.cornerRadius = 22
        secureBlur.clipsToBounds = true
        secureBlur.translatesAutoresizingMaskIntoConstraints = false

        secureBar.translatesAutoresizingMaskIntoConstraints = false
        secureBar.isHidden = false
        secureBar.isUserInteractionEnabled = false
        secureBlur.alpha = 0
        secureLock.alpha = 0
        inputField.textColor = .clear
        inputField.tintColor = .clear
        inputField.placeholder = nil
        secureBar.addSubview(secureBlur)
        secureBar.addSubview(secureLock)
        secureBar.addSubview(inputField)
        addSubview(secureBar)

        let bottom = secureBar.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor, constant: -8)
        bottom.priority = .defaultHigh
        secureBarBottom = bottom

        NSLayoutConstraint.activate([
            secureBar.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
            secureBar.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),
            secureBar.heightAnchor.constraint(equalToConstant: 44),
            bottom,
            secureBlur.leadingAnchor.constraint(equalTo: secureBar.leadingAnchor),
            secureBlur.trailingAnchor.constraint(equalTo: secureBar.trailingAnchor),
            secureBlur.topAnchor.constraint(equalTo: secureBar.topAnchor),
            secureBlur.bottomAnchor.constraint(equalTo: secureBar.bottomAnchor),
            secureLock.leadingAnchor.constraint(equalTo: secureBar.leadingAnchor, constant: 14),
            secureLock.centerYAnchor.constraint(equalTo: secureBar.centerYAnchor),
            secureLock.widthAnchor.constraint(equalToConstant: 16),
            secureLock.heightAnchor.constraint(equalToConstant: 16),
            inputField.leadingAnchor.constraint(equalTo: secureLock.trailingAnchor, constant: 10),
            inputField.trailingAnchor.constraint(equalTo: secureBar.trailingAnchor, constant: -14),
            inputField.centerYAnchor.constraint(equalTo: secureBar.centerYAnchor),
        ])
    }

    private func applyFieldConfiguration(for kind: TakeoverFieldKind?) {
        clearInputField()
        let contentType: UITextContentType? =
            switch kind {
            case .username: .username
            case .currentPassword: .password
            case .newPassword: .newPassword
            case .oneTimeCode: .oneTimeCode
            case .other, nil: nil
            }
        let isPassword = kind?.isPassword == true
        inputField.textContentType = contentType
        inputField.isSecureTextEntry = isPassword
        inputField.keyboardType = .default
        if isFieldFocused { inputField.reloadInputViews() }
    }

    private func updateSecureBarVisibility() {
        let showDots = showsKeyboard && state?.acceptsInput == true && state?.fieldKind?.isPassword == true
        secureBar.isHidden = false
        secureBar.alpha = 1
        secureBar.isUserInteractionEnabled = showDots
        secureBlur.alpha = showDots ? 1 : 0
        secureLock.alpha = showDots ? 1 : 0
        inputField.textColor = showDots ? .label : .clear
        inputField.tintColor = showDots ? .tintColor : .clear
        inputField.placeholder = showDots ? String(localized: "Password") : nil
        if !showDots { clearInputField() }
        let barOffset: CGFloat = autofillBar != nil && traitCollection.userInterfaceIdiom != .pad ? -62 : -8
        secureBarBottom?.constant = barOffset
        if keyboardCovered > 0 { makeRoom(forKeyboard: keyboardCovered, over: Self.zoomTime) }
    }

    private func clearInputField() {
        inputField.text = ""
    }

    /// Holds the keyboard all through Control, so a hardware one works at once, with or without the one on screen.
    func updateKeyboard(isShown: Bool) {
        if isShown != showsKeyboard {
            showsKeyboard = isShown
            inputField.showsSoftKeyboard = isShown
            if !isShown {
                clearInputField()
                makeRoom(forKeyboard: 0, over: Self.zoomTime)
            }
            updateSecureBarVisibility()
        }
        let holds = isShown || state?.isControlling == true
        if holds, !isFieldFocused {
            inputField.becomeFirstResponder()
        } else if !holds, isFieldFocused {
            clearInputField()
            inputField.resignFirstResponder()
        }
    }

    // MARK: - Actions - Autofill & Secure Input

    private func updateAutofill(passwords: OrbitLivePasswords?, logins: [OrbitLivePasswords.Login]) {
        guard let state, state.isShown, state.hasPicture, state.acceptsInput,
            let passwords, let origin = state.siteOrigin, let kind = state.fieldKind, kind.isCredentialField,
            !logins.isEmpty, showsKeyboard
        else {
            offeredOrigin = nil
            offeredKind = nil
            offeredLogins = []
            hideAutofillBar()
            return
        }
        guard offeredOrigin != origin || offeredKind != kind || offeredLogins != logins else { return }
        offeredOrigin = origin
        offeredKind = kind
        offeredLogins = logins
        showAutofillBar(logins: logins, kind: kind, passwords: passwords)
    }

    private func showAutofillBar(
        logins: [OrbitLivePasswords.Login], kind: TakeoverFieldKind, passwords: OrbitLivePasswords
    ) {
        hideAutofillBar()
        let accounts = logins.map {
            AutofillAccount(
                id: $0.id, mark: $0.mark(for: kind), username: $0.username,
                host: $0.host, name: $0.title, usedAt: $0.usedAt)
        }
        let take: (AutofillAccount) -> Void = { [weak self, weak passwords] account in
            guard let self, let passwords, let login = logins.first(where: { $0.id == account.id }) else { return }
            self.clearInputField()
            self.fillTask?.cancel()
            self.fillTask = Task {
                await passwords.fill(login, for: kind, into: self.controller)
            }
        }
        if traitCollection.userInterfaceIdiom == .pad {
            let items = iPadItems(for: accounts, take: take)
            let group = UIBarButtonItemGroup(barButtonItems: items, representativeItem: nil)
            inputField.inputAssistantItem.leadingBarButtonGroups.append(group)
            assistantGroup = group
            return
        }
        let view = UIHostingConfiguration {
            MobileAutofillBar(
                offer: .accounts(accounts), showsPasswordsKey: false,
                take: take, takeStrongPassword: {}, openPasswords: {})
        }
        .margins(.all, 0).makeContentView()
        view.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let aboveKeyboard = view.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor, constant: -8)
        aboveKeyboard.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            aboveKeyboard,
        ])
        autofillBar = view
        autofillBarBottom = aboveKeyboard
        updateSecureBarVisibility()
    }

    private func iPadItems(
        for accounts: [AutofillAccount], take: @escaping (AutofillAccount) -> Void
    ) -> [UIBarButtonItem] {
        guard let best = accounts.first else { return [] }
        func action(_ account: AutofillAccount) -> UIAction {
            UIAction(
                title: account.title, subtitle: account.detail, image: UIImage(systemName: account.mark.symbol)
            ) { _ in take(account) }
        }
        var look = UIButton.Configuration.plain()
        let bestAction = action(best)
        look.image = bestAction.image
        look.title = bestAction.title
        look.imagePadding = 6
        look.titleLineBreakMode = .byTruncatingMiddle
        look.baseForegroundColor = .label
        look.preferredSymbolConfigurationForImage = .init(textStyle: .footnote)
        let button = UIButton(configuration: look, primaryAction: bestAction)
        button.accessibilityHint = String(localized: "Fills this page")
        button.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        let primary = UIBarButtonItem(customView: button)
        guard accounts.count > 1 else { return [primary] }
        let more = UIBarButtonItem(
            title: String(localized: "More Accounts"), image: UIImage(systemName: "chevron.up.chevron.down"),
            menu: UIMenu(children: accounts.map(action)))
        return [primary, more]
    }

    private func hideAutofillBar() {
        autofillBar?.removeFromSuperview()
        autofillBar = nil
        autofillBarBottom = nil
        if let assistantGroup {
            inputField.inputAssistantItem.leadingBarButtonGroups.removeAll { $0 === assistantGroup }
            self.assistantGroup = nil
        }
    }

    private func updateBlockedNotice() {
        guard let state, state.isShown, state.hasPicture, state.acceptsInput,
            state.fieldBlocked, state.siteOrigin == nil
        else {
            blockedNotice?.removeFromSuperview()
            blockedNotice = nil
            return
        }
        if blockedNotice == nil {
            let notice = UIHostingConfiguration {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").font(.caption.weight(.semibold))
                    Text("macOS blocks typing into this password field from Screen Sharing. Type it on that Mac.")
                        .font(.callout)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)
                .accessibilityIdentifier("orbit-live-secure-input-notice")
            }
            .margins(.all, 0).makeContentView()
            notice.backgroundColor = .clear
            notice.isUserInteractionEnabled = false
            addSubview(notice)
            blockedNotice = notice
        }
        placeBlockedNotice()
    }

    private func placeBlockedNotice() {
        guard let notice = blockedNotice else { return }
        let size = notice.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let pic = canvas.rect
        let anchor: CGPoint
        if let point = tappedAt ?? state?.field {
            anchor = CGPoint(x: pic.minX + point.x * pic.width, y: pic.minY + point.y * pic.height + 24)
        } else {
            anchor = CGPoint(x: pic.midX, y: pic.minY + 64)
        }
        let x = min(max(12, anchor.x - size.width / 2), max(12, bounds.width - size.width - 12))
        let y = min(max(56, anchor.y), max(56, bounds.height - size.height - 12))
        notice.frame = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    @objc private func keyboardMoved(_ notification: Notification) {
        guard let window, let end = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return
        }
        let frame = convert(end, from: window.screen.coordinateSpace)
        // A keyboard that floats or is split covers no whole edge, so there is nothing to make room above.
        let isDocked = frame.maxY >= bounds.maxY - 1 && frame.width >= bounds.width - 1
        let isGone = notification.name == UIResponder.keyboardWillHideNotification
        let covered = showsKeyboard && isDocked && !isGone ? max(0, bounds.maxY - max(0, frame.minY)) : 0
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval
        makeRoom(forKeyboard: covered, over: duration.flatMap { $0 > 0 ? $0 : nil } ?? Self.zoomTime)
    }

    private var accessoryClearance: CGFloat {
        guard showsKeyboard else { return 0 }
        let hasSecure = state?.fieldKind?.isPassword == true
        let hasAutofill = autofillBar != nil && traitCollection.userInterfaceIdiom != .pad
        return (hasSecure ? 56 : 0) + (hasAutofill ? 56 : 0)
    }

    /// Zooms in on the field as the keyboard comes, and back out as it goes, unless the person zoomed by hand.
    private func makeRoom(forKeyboard covered: CGFloat, over duration: TimeInterval) {
        keyboardCovered = covered
        let total = covered > 0 ? covered + accessoryClearance : 0
        guard total != canvas.cover.bottom else { return }
        let comes = canvas.cover.bottom == 0
        measure()
        canvas.cover.bottom = total
        if comes {
            showField()
        } else if covered == 0, zoom == .typing {
            setZoom(.fit)
            canvas.show(at: 1)
        }
        place(over: duration)
    }

    /// Puts the field in the middle of what the keyboard leaves open, large enough to read what is typed.
    private func showField() {
        guard !isPinching, let state else { return }
        let field = state.field ?? tappedAt ?? CGPoint(x: 0.5, y: 0.5)
        guard zoom == .fit || zoom == .typing else { return canvas.show(field, at: canvas.zoom) }
        let legible = canvas.typingZoom(of: state.remote)
        canvas.show(field, at: legible)
        // An iPad shows the page large enough already, and then it only moves.
        setZoom(legible > 1 ? .typing : .fit)
    }

    /// Tells the view around this once it is done updating, since a keyboard can come up as it does.
    private func setZoom(_ mode: OrbitLiveCanvas.ZoomMode) {
        guard mode != zoom else { return }
        zoom = mode
        Task { [weak self] in
            guard let self, zoom == mode else { return }
            onZoomed?(mode)
        }
    }

    func textField(
        _ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String
    ) -> Bool {
        // Leave active IME compositions (CJK, dead keys, dictation) to complete before sending.
        if !textField.isSecureTextEntry, textField.markedTextRange != nil { return true }
        if string == "\n" {
            press(Self.returnKeyCode)
            clearInputField()
            return false
        }
        if string.isEmpty, range.length > 0 {
            for _ in 0..<range.length { press(Self.deleteKeyCode) }
            return textField.isSecureTextEntry
        }
        if range.length > 0 {
            for _ in 0..<range.length { press(Self.deleteKeyCode) }
        }
        if !string.isEmpty {
            controller.sendInput(AskTakeoverInput(kind: .text, text: string))
        }
        return textField.isSecureTextEntry
    }

    @objc private func textDidChange() {
        guard !inputField.isSecureTextEntry, inputField.markedTextRange == nil,
            let text = inputField.text, !text.isEmpty
        else { return }
        controller.sendInput(AskTakeoverInput(kind: .text, text: text))
        clearInputField()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        press(Self.returnKeyCode)
        clearInputField()
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        releaseKeyboard()
        onKeyboardDismissed?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { releaseKeyboard() }
    }

    fileprivate func releaseKeyboard() {
        fillTask?.cancel()
        fillTask = nil
        clearInputField()
        hideAutofillBar()
        stopRepeating()
        dragLocked = false
        controller.releaseInputs()
        placeCursorLayer()
    }

    private func press(_ keyCode: UInt16, modifiers: UInt64 = 0, text: String? = nil) {
        controller.sendInput(AskTakeoverInput(kind: .keyDown, keyCode: keyCode, modifiers: modifiers, text: text))
        controller.sendInput(AskTakeoverInput(kind: .keyUp, keyCode: keyCode, modifiers: modifiers))
    }

    // MARK: - Actions - Hardware Keyboard

    /// Takes ⌘W, Tab and the rest for the other Mac before Ohm's own shortcuts do, and leaves typing to the system.
    private func handlePressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let left = presses.filter { $0.key.map(take) != true }
        if !left.isEmpty { super.pressesBegan(left, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses)
        super.pressesCancelled(presses, with: event)
    }

    private func take(_ key: UIKey) -> Bool {
        guard state?.acceptsInput == true, let keyCode = Self.keyCode(for: key) else { return false }
        let modifiers = Self.modifiers(key.modifierFlags)
        guard key.modifierFlags.isDisjoint(with: Self.shortcutModifiers) else {
            // It comes up at once, as from a Mac, so nothing stays down there when ⌘ is let go of first.
            press(keyCode, modifiers: modifiers, text: Self.characterKeys[key.keyCode].map { _ in key.characters })
            return true
        }
        hold(AskTakeoverInput(kind: .keyDown, keyCode: keyCode, modifiers: modifiers))
        return true
    }

    /// Presses a key until it is let go of. The system repeats only what it types itself, so this repeats the rest.
    private func hold(_ input: AskTakeoverInput) {
        stopRepeating()
        guard window != nil, controller.sendInput(input), let keyCode = input.keyCode, keyCode != Self.escapeKeyCode
        else { return }
        let generation = controller.inputGeneration
        let task = Task { [weak self, weak controller] in
            var pause = Duration.milliseconds(400)
            while (try? await Task.sleep(for: pause)) != nil {
                guard !Task.isCancelled, self?.window != nil, let controller,
                    controller.inputGeneration == generation, controller.acceptsInput, controller.sendInput(input)
                else { return }
                pause = .milliseconds(50)
            }
        }
        repeating = (keyCode, task)
    }

    /// The controller drops the release of a key it never pressed, such as one the system typed.
    private func release(_ presses: Set<UIPress>) {
        for key in presses.compactMap(\.key) {
            guard let keyCode = Self.specialKeys[key.keyCode] ?? Self.editingKeys[key.keyCode] else { continue }
            if repeating?.keyCode == keyCode { stopRepeating() }
            controller.sendInput(
                AskTakeoverInput(kind: .keyUp, keyCode: keyCode, modifiers: Self.modifiers(key.modifierFlags)))
        }
    }

    private func stopRepeating() {
        repeating?.task.cancel()
        repeating = nil
    }

    /// The Mac's code for a key that goes over as one, or nil for one the system types.
    private static func keyCode(for key: UIKey) -> UInt16? {
        if let special = specialKeys[key.keyCode] { return special }
        if let editing = editingKeys[key.keyCode] { return modifiers(key.modifierFlags) == 0 ? nil : editing }
        return key.modifierFlags.isDisjoint(with: shortcutModifiers) ? nil : characterKeys[key.keyCode]
    }

    private static func modifiers(_ flags: UIKeyModifierFlags) -> UInt64 {
        let bits: [(UIKeyModifierFlags, UInt64)] = [(.shift, 1), (.control, 2), (.alternate, 4), (.command, 8)]
        return bits.reduce(0) { flags.contains($1.0) ? $0 | $1.1 : $0 }
    }

    // MARK: - Actions - Pointer

    /// Clicks at once. A second tap soon after is the second click of a double-click, as a mouse sends it.
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard state?.acceptsInput == true else {
            onTap?()
            return
        }
        if usesTouchpad, isFinger {
            if dragLocked {
                dragLocked = false
                sendNormalized(.pointerUp, at: touchpadCursor, button: 0, count: 1)
                placeCursorLayer()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let isSecond = lastTap.map { now - $0.time < Self.doubleTapTime } ?? false
            lastTap = isSecond ? nil : (now, touchpadCursor)
            tappedAt = touchpadCursor
            sendNormalized(.pointerDown, at: touchpadCursor, button: 0, count: isSecond ? 2 : 1)
            sendNormalized(.pointerUp, at: touchpadCursor, button: 0, count: isSecond ? 2 : 1)
            return
        }
        let (place, now) = (gesture.location(in: self), ProcessInfo.processInfo.systemUptime)
        let isSecond =
            lastTap.map {
                now - $0.time < Self.doubleTapTime
                    && hypot($0.place.x - place.x, $0.place.y - place.y) < Self.doubleTapDistance
            } ?? false
        lastTap = isSecond ? nil : (now, place)
        tappedAt = canvas.point(at: place).map { CGPoint(x: $0.u, y: $0.v) }
        click(at: place, button: 0, count: isSecond ? 2 : 1)
    }

    /// Clicks with the other button where the pointer is, or between the two fingers when they point directly.
    @objc private func rightClicked(_ gesture: UITapGestureRecognizer) {
        guard state?.acceptsInput == true else {
            onTap?()
            return
        }
        guard usesTouchpad else { return click(at: gesture.location(in: self), button: 1, count: 1) }
        sendNormalized(.pointerDown, at: touchpadCursor, button: 1, count: 1)
        sendNormalized(.pointerUp, at: touchpadCursor, button: 1, count: 1)
    }

    @objc private func pressedLong(_ gesture: UIGestureRecognizer) {
        let begins = gesture is UITapGestureRecognizer ? gesture.state == .ended : gesture.state == .began
        guard begins else { return }
        if usesTouchpad, isFinger, !(gesture is UITapGestureRecognizer) {
            if dragLocked { return }
            dragLocked = true
            sendNormalized(.pointerDown, at: touchpadCursor, button: 0, count: 1)
            placeCursorLayer()
            return
        }
        click(at: gesture.location(in: self), button: 1, count: 1)
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        if gesture.state == .changed {
            let place = gesture.location(in: self)
            if let point = canvas.point(at: place) {
                touchpadCursor = CGPoint(x: point.u, y: point.v)
                placeCursorLayer()
            }
            send(.pointerMove, at: place)
        }
    }

    /// Drags on the other Mac, moves the relative cursor in touchpad mode, or moves a magnified picture while watching.
    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began {
            dragsPicture = isFinger && state?.isHandoff == true && canvas.zoom > 1
            lastDragPlace = gesture.location(in: self)
            lastDragTime = ProcessInfo.processInfo.systemUptime
        }
        guard state?.acceptsInput == true, !dragsPicture else {
            guard gesture.state == .changed else { return }
            return moveOrScroll(gesture)
        }
        if usesTouchpad, isFinger {
            let place = gesture.location(in: self)
            let now = ProcessInfo.processInfo.systemUptime
            let delta = CGSize(width: place.x - lastDragPlace.x, height: place.y - lastDragPlace.y)
            let speed = hypot(delta.width, delta.height) / max(0.004, CGFloat(now - lastDragTime))
            lastDragPlace = place
            lastDragTime = now
            let scaled = Self.scaledDelta(delta, velocity: speed)
            let pic = canvas.rect
            guard pic.width > 0, pic.height > 0 else { return }
            touchpadCursor = CGPoint(
                x: min(1, max(0, touchpadCursor.x + scaled.width / pic.width)),
                y: min(1, max(0, touchpadCursor.y + scaled.height / pic.height)))
            placeCursorLayer()
            sendNormalized(.pointerMove, at: touchpadCursor, button: dragLocked ? 0 : nil)
            return
        }
        let place = gesture.location(in: self)
        switch gesture.state {
        case .began:
            // It began where the finger came down, not where it was first known to drag.
            send(.pointerDown, at: touchedAt, button: 0, count: 1)
            send(.pointerMove, at: place, button: 0, clamps: true)
        case .changed: send(.pointerMove, at: place, button: 0, clamps: true)
        case .ended, .cancelled, .failed: send(.pointerUp, at: place, button: 0, count: 1, clamps: true)
        default: break
        }
    }

    private func sendNormalized(
        _ kind: AskTakeoverInput.Kind, at point: CGPoint, button: Int? = nil, count: Int? = nil
    ) {
        controller.sendInput(
            AskTakeoverInput(kind: kind, u: point.x, v: point.y, button: button, clickCount: count))
    }

    private func click(at place: CGPoint, button: Int, count: Int) {
        send(.pointerDown, at: place, button: button, count: count)
        send(.pointerUp, at: place, button: button, count: count)
    }

    private func send(
        _ kind: AskTakeoverInput.Kind, at place: CGPoint, button: Int? = nil, count: Int? = nil, clamps: Bool = false
    ) {
        guard let point = canvas.point(at: place, clamps: clamps) else { return }
        controller.sendInput(
            AskTakeoverInput(kind: kind, u: point.u, v: point.v, button: button, clickCount: count))
    }

    // MARK: - Actions - Scrolling & Zooming

    /// Moves a magnified picture first, and scrolls on the other Mac with what is left at its edge.
    @objc private func scrolled(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { localScroll = isPinching }
        guard gesture.state == .changed else { return }
        moveOrScroll(gesture, scrolls: !localScroll && !isPinching)
    }

    private func moveOrScroll(_ gesture: UIPanGestureRecognizer, scrolls: Bool = true) {
        let left = move(by: gesture.translation(in: self))
        gesture.setTranslation(.zero, in: self)
        guard scrolls, left != .zero, let point = canvas.point(at: gesture.location(in: self)) else { return }
        controller.sendInput(
            AskTakeoverInput(
                kind: .scroll, u: point.u, v: point.v, deltaX: Double(left.width * Self.scrollSpeed),
                deltaY: Double(left.height * Self.scrollSpeed), modifiers: Self.modifiers(gesture.modifierFlags)))
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            isPinching = true
            localScroll = true
            // A drag the first finger began isn't one any more.
            drag.isEnabled = false
            drag.isEnabled = true
        case .changed:
            canvas.zoom(by: gesture.scale, around: gesture.location(in: self))
            gesture.scale = 1
            place()
        case .ended, .cancelled, .failed:
            isPinching = false
            zoom = canvas.zoom == 1 ? .fit : .manual
            onZoomed?(zoom)
            place()
        default: break
        }
    }

    private func move(by distance: CGPoint) -> CGSize {
        let left = canvas.move(by: CGSize(width: distance.x, height: distance.y))
        controller.picture.place(in: canvas.rect)
        return left
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === drag { (touchedAt, isFinger) = (touch.location(in: self), touch.type == .direct) }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        // Two fingers zoom and move the picture together. A drag of one finger goes on its own.
        gestureRecognizer !== drag && other !== drag
    }
}
