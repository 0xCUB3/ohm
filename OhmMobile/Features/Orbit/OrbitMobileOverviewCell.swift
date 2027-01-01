import UIKit

/// An open tab's card in the tab overview, with its name under it. Swiped to
/// the leading edge it closes, as Safari's does.
///
/// It follows its own tab, so a new title, icon or picture redraws one card.
final class OrbitMobileOverviewCell: UICollectionViewCell {
    // MARK: - Static Variables

    private static let labelSpacing: CGFloat = 7
    private static let iconSize: CGFloat = 16
    private static let iconCornerRadius: CGFloat = 4
    private static let iconTextSpacing: CGFloat = 5
    private static let labelHorizontalPadding: CGFloat = 4
    private static let speakerWidth: CGFloat = 18
    private static let placeholderIconSize: CGFloat = 44
    private static let placeholderIconCornerRadius: CGFloat = 10
    /// How far ahead of the finger its speed counts, in seconds, and the share
    /// of its width a card has to be headed out by to close.
    private static let lookahead: CGFloat = 0.2
    private static let closeShare: CGFloat = 0.5

    // MARK: - Variables

    let face = OrbitMobileCardFace()
    /// The face and the name under it, which a swipe moves within the cell.
    private let card = UIView()
    private let labelFavicon = OrbitMobileFaviconView(
        size: iconSize, cornerRadius: iconCornerRadius, fetchesMissingIcon: true)
    private let titleLabel = UILabel()
    /// Shows after the name while the tab plays sound, or is muted.
    private let speaker = UIImageView()
    private let placeholderFavicon = OrbitMobileFaviconView(
        size: placeholderIconSize, cornerRadius: placeholderIconCornerRadius)
    private let askPreview = OrbitMobileAskCardPreview()
    private let swipe = UIPanGestureRecognizer()
    private var tab: TabStateModel?
    private weak var model: MobileBrowserRootModel?
    private weak var host: (any OrbitMobileOverviewHost)?
    /// Moves the card by so many places, or answers nil where there is none.
    private var move: (Int) -> (() -> Void)? = { _ in nil }

    private var isPrivacyHidden = false

    private var isOutOfSight: Bool { host?.showsCards != true || host?.isLeaving == true }
    private var canClose: Bool { tab?.placement.isDurable == false }

    // MARK: - Initializers

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(card)
        card.addSubview(face)
        card.addSubview(labelFavicon)
        card.addSubview(titleLabel)
        card.addSubview(speaker)
        speaker.contentMode = .center
        speaker.tintColor = .secondaryLabel
        speaker.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption2, scale: .medium)
        speaker.isHidden = true
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        updateTitleMetrics()
        labelFavicon.isHidden = true
        titleLabel.isHidden = true
        face.closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        swipe.addTarget(self, action: #selector(followSwipe))
        swipe.maximumNumberOfTouches = 1
        swipe.delegate = self
        contentView.addGestureRecognizer(swipe)
        isAccessibilityElement = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) {
            (cell: Self, _) in
            cell.updateTitleMetrics()
            cell.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions - Tab

    override func prepareForReuse() {
        super.prepareForReuse()
        labelFavicon.cancelPendingFetch()
        tab = nil
        model = nil
        host = nil
        move = { _ in nil }
        isPrivacyHidden = false
        clearPrivacyContent()
    }

    func setPrivacyHidden(_ hidden: Bool) {
        isPrivacyHidden = hidden
        if hidden {
            clearPrivacyContent()
        } else {
            setNeedsUpdateProperties()
        }
    }

    private func clearPrivacyContent() {
        labelFavicon.isHidden = true
        titleLabel.isHidden = true
        titleLabel.text = nil
        speaker.isHidden = true
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        accessibilityLabel = nil
        accessibilityValue = nil
        accessibilityTraits = .none
        accessibilityCustomActions = nil
        if model?.selectedSpaceIsLocked == true { face.show(nil) }
    }

    func show(
        _ tab: TabStateModel, in model: MobileBrowserRootModel, host: any OrbitMobileOverviewHost,
        move: @escaping (Int) -> (() -> Void)?
    ) {
        if self.tab?.id != tab.id {
            face.show(nil)
            // Not as the cell is let go of, which is while its last card is still on its way out.
            card.layer.removeAllAnimations()
            slide(to: 0)
        }
        (self.tab, self.model, self.host, self.move) = (tab, model, host, move)
        isPrivacyHidden = model.selectedSpaceIsLocked || isOutOfSight
        setNeedsUpdateProperties()
    }

    override func updateProperties() {
        super.updateProperties()
        guard let tab, let model else {
            clearPrivacyContent()
            return
        }
        let isLocked = model.selectedSpaceIsLocked
        let hidesAX = isPrivacyHidden || isLocked || isOutOfSight
        if isLocked {
            clearPrivacyContent()
            face.closeButton.isHidden = true
            swipe.isEnabled = false
            return
        }
        let favicons = model.browser.core.state.favicons
        if let picture = model.tabPictures[tab.id] {
            face.show(picture, band: model.tabPictures.band(of: tab.id))
        } else if model.tabPictures.isKept(tab.id), !model.tabPictures.isUnderMemoryPressure {
            model.tabPictures.prefetch([tab.id])
        } else if tab.nativeView == .ask {
            if face.picture !== askPreview { face.show(askPreview) }
            askPreview.configure(title: model.shellTabTitle(for: tab))
        } else if face.picture !== placeholderFavicon {
            face.show(placeholderFavicon)
        }
        if face.picture === placeholderFavicon {
            placeholderFavicon.configure(tab: tab, favicons: favicons)
        }
        let isShown = tab.id == model.browser.shownTab?.id
        face.isSelected = isShown
        face.isHidden = tab.id == host?.hiddenTabID
        face.closeButton.isHidden = !canClose
        swipe.isEnabled = canClose

        let title = model.shellTabTitle(for: tab)
        labelFavicon.isHidden = false
        titleLabel.isHidden = false
        labelFavicon.configure(tab: tab, favicons: favicons)
        if titleLabel.text != title {
            titleLabel.text = title
            setNeedsLayout()
        }
        let audio = audio(of: tab, in: model)
        if speaker.isHidden != (audio == nil) {
            speaker.isHidden = audio == nil
            setNeedsLayout()
        }
        if let audio {
            speaker.image = UIImage(systemName: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }

        if hidesAX {
            isAccessibilityElement = false
            accessibilityElementsHidden = true
            accessibilityLabel = nil
            accessibilityValue = nil
            accessibilityTraits = .none
            accessibilityCustomActions = nil
            return
        }
        isAccessibilityElement = true
        accessibilityElementsHidden = false
        accessibilityLabel = title
        accessibilityValue = audio.map {
            $0.isMuted ? String(localized: "Muted") : String(localized: "Playing Audio")
        }
        accessibilityTraits = isShown ? [.button, .selected] : .button
        accessibilityCustomActions = [
            canClose ? (String(localized: "Close \(title)"), close) : nil,
            move(-1).map { (String(localized: "Move Earlier"), $0) },
            move(1).map { (String(localized: "Move Later"), $0) },
            audio.map { audio in
                (
                    audio.isMuted ? String(localized: "Unmute Tab") : String(localized: "Mute Tab"),
                    { [weak model] in model?.pages.setMuted(!audio.isMuted, matching: audio.owner) }
                )
            },
        ].compactMap { action in
            action.map { name, perform in
                UIAccessibilityCustomAction(name: name) { _ in
                    perform()
                    return true
                }
            }
        }
    }

    private func audio(of tab: TabStateModel, in model: MobileBrowserRootModel) -> BrowserMediaSessionSnapshot? {
        guard let space = model.browser.shownSpace else { return nil }
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return model.pages.mediaSession(matching: assignment).flatMap { $0.isAudible || $0.isMuted ? $0 : nil }
    }

    // MARK: - Actions - Layout

    /// The room under a card for its tab's name.
    static func labelHeight(for traits: UITraitCollection) -> CGFloat {
        let line = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits).lineHeight
        return ceil(labelSpacing + line * (traits.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1) + 4)
    }

    private func updateTitleMetrics() {
        let base = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
        var fontTraits = base.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any] ?? [:]
        fontTraits[.weight] = traitCollection.legibilityWeight == .bold ? UIFont.Weight.bold : UIFont.Weight.semibold
        titleLabel.font = UIFont(
            descriptor: base.fontDescriptor.addingAttributes([.traits: fontTraits]), size: base.pointSize)
        titleLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let labelHeight = Self.labelHeight(for: traitCollection)
        let size = contentView.bounds.size
        // Its frame is where a swipe has it.
        card.bounds.size = size
        card.center = CGPoint(x: size.width / 2, y: size.height / 2)
        face.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height - labelHeight)

        let areaTop = face.frame.maxY + Self.labelSpacing
        let areaWidth = max(0, size.width - Self.labelHorizontalPadding * 2)
        let areaHeight = max(0, labelHeight - Self.labelSpacing)
        let speakerWidth = speaker.isHidden ? 0 : Self.speakerWidth
        let maxTextWidth = max(0, areaWidth - Self.iconSize - Self.iconTextSpacing - speakerWidth)
        let textSize = titleLabel.sizeThatFits(CGSize(width: maxTextWidth, height: areaHeight))
        let textWidth = min(maxTextWidth, ceil(textSize.width))
        let textHeight = min(areaHeight, ceil(textSize.height))
        let rowWidth = Self.iconSize + Self.iconTextSpacing + textWidth + speakerWidth
        let rowStartX = Self.labelHorizontalPadding + (areaWidth - rowWidth) / 2
        let rowHeight = max(Self.iconSize, textHeight)
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let iconX = isRTL ? rowStartX + speakerWidth + textWidth + Self.iconTextSpacing : rowStartX
        let textX = isRTL ? rowStartX + speakerWidth : rowStartX + Self.iconSize + Self.iconTextSpacing
        labelFavicon.frame = CGRect(
            x: iconX, y: areaTop + (rowHeight - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
        titleLabel.frame = CGRect(
            x: textX, y: areaTop + (rowHeight - textHeight) / 2, width: textWidth, height: textHeight)
        speaker.frame = CGRect(
            x: isRTL ? rowStartX : textX + textWidth, y: areaTop, width: speakerWidth, height: rowHeight)
    }

    // MARK: - Actions - Closing

    private func close() {
        guard let tab else { return }
        UIImpactFeedbackGenerator(style: .light, view: self).impactOccurred()
        model?.closeTab(tab.id)
    }

    @objc private func followSwipe() {
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let sign: CGFloat = isRTL ? -1 : 1
        let distance = swipe.translation(in: self).x * sign
        let velocity = swipe.velocity(in: self).x * sign
        switch swipe.state {
        case .began, .changed:
            // The other way there is nothing to do, so the card holds on.
            let offset = distance < 0 ? distance : VersoPillDrag.band(distance, limit: 42)
            slide(to: offset * sign)
        case .ended where distance < 0 && distance + velocity * Self.lookahead < -bounds.width * Self.closeShare:
            // The card itself goes on out of the window while the others take its place.
            let exitOffset = isRTL ? (superview?.bounds.width ?? bounds.width) - frame.minX : -frame.maxX
            UIView.animate(springDuration: 0.3) { slide(to: exitOffset) }
            close()
        case .ended, .cancelled, .failed:
            UIView.animate(springDuration: 0.3, bounce: 0.1) { slide(to: 0) }
        default: break
        }
    }

    private func slide(to offset: CGFloat) {
        card.transform = CGAffineTransform(translationX: offset, y: 0)
        layer.zPosition = offset == 0 ? 0 : 1
    }
}

// MARK: - UIGestureRecognizerDelegate

extension OrbitMobileOverviewCell: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === swipe else { return super.gestureRecognizerShouldBegin(recognizer) }
        let velocity = swipe.velocity(in: self)
        let sign: CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        return velocity.x * sign < 0 && abs(velocity.x) > abs(velocity.y) * 1.25
    }
}

/// Native UIKit equivalent of `OrbitTabFaviconView` for zero-mount scrolling in overview cells.
private final class OrbitMobileFaviconView: UIView {
    // MARK: - Static Variables

    private static let defaultSymbols: Set<String> = ["globe", "star", "flag.fill"]

    // MARK: - Variables

    private let iconSize: CGFloat
    private let iconCornerRadius: CGFloat
    private let fetchesMissingIcon: Bool
    private let imageView = UIImageView()
    private let textLabel = UILabel()
    private var isDarkMark = false
    private var fetchTask: Task<Void, Never>?
    private var fetchedTarget: (tabID: UUID, address: URL)?

    // MARK: - Initializers

    init(size: CGFloat, cornerRadius: CGFloat, fetchesMissingIcon: Bool = false) {
        self.iconSize = size
        self.iconCornerRadius = cornerRadius
        self.fetchesMissingIcon = fetchesMissingIcon
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        imageView.layer.cornerCurve = .continuous
        textLabel.textAlignment = .center
        textLabel.layer.cornerCurve = .continuous
        addSubview(imageView)
        addSubview(textLabel)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            view.updateImageBackground()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { fetchTask?.cancel() }

    // MARK: - Actions

    func configure(tab: TabStateModel, favicons: FaviconAssets) {
        if let icon = favicons.icon(of: tab.id),
            let image = OrbitFaviconCache.shared.image(for: icon, targetPoints: iconSize)
        {
            cancelPendingFetch()
            showImage(image, isDarkMark: OrbitFaviconCache.shared.isDarkMark(icon))
        } else if let emoji = tab.emojiIcon {
            cancelPendingFetch()
            showText(
                emoji, font: .systemFont(ofSize: iconSize * 0.78), textColor: .label, backgroundColor: .clear,
                cornerRadius: 0)
        } else if tab.isStartPage {
            cancelPendingFetch()
            showSymbol(tab.symbol, pointSize: iconSize * 0.84, weight: .regular)
        } else if tab.nativeView == nil, !tab.symbol.isEmpty, !Self.defaultSymbols.contains(tab.symbol),
            !tab.symbol.hasPrefix(TabIconMode.emojiPrefix)
        {
            cancelPendingFetch()
            showSymbol(tab.symbol, pointSize: iconSize * 0.68, weight: .medium)
        } else if tab.nativeView == nil, let host = tab.address?.host(),
            let name = host.split(separator: ".").first(where: { $0 != "www" })
        {
            let letter = String(name.first ?? "•").localizedUppercase
            showText(
                letter, font: Self.roundedFont(size: iconSize * 0.55), textColor: .white,
                backgroundColor: .systemGray, cornerRadius: iconSize * 0.225)
            if fetchesMissingIcon, let address = tab.address {
                scheduleFetch(for: tab.id, address: address, favicons: favicons)
            } else {
                cancelPendingFetch()
            }
        } else {
            cancelPendingFetch()
            showSymbol(Self.fallbackSymbol(for: tab.nativeView), pointSize: iconSize * 0.68, weight: .medium)
        }
    }

    func cancelPendingFetch() {
        fetchTask?.cancel()
        fetchTask = nil
        fetchedTarget = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frame = CGRect(
            x: (bounds.width - iconSize) / 2, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
        imageView.frame = frame
        textLabel.frame = frame
    }

    private func showImage(_ image: UIImage, isDarkMark: Bool) {
        textLabel.isHidden = true
        imageView.isHidden = false
        if imageView.image !== image { imageView.image = image }
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = nil
        imageView.layer.cornerRadius = iconCornerRadius
        imageView.clipsToBounds = true
        self.isDarkMark = isDarkMark
        updateImageBackground()
    }

    private func showSymbol(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight) {
        textLabel.isHidden = true
        imageView.isHidden = false
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        imageView.image = UIImage(systemName: name, withConfiguration: configuration)
        imageView.contentMode = .center
        imageView.tintColor = .secondaryLabel
        imageView.layer.cornerRadius = 0
        imageView.clipsToBounds = false
        isDarkMark = false
        imageView.backgroundColor = .clear
    }

    private func showText(
        _ text: String, font: UIFont, textColor: UIColor, backgroundColor: UIColor, cornerRadius: CGFloat
    ) {
        imageView.isHidden = true
        isDarkMark = false
        imageView.backgroundColor = .clear
        textLabel.isHidden = false
        if textLabel.text != text { textLabel.text = text }
        textLabel.font = font
        textLabel.textColor = textColor
        textLabel.backgroundColor = backgroundColor
        textLabel.layer.cornerRadius = cornerRadius
        textLabel.clipsToBounds = cornerRadius > 0
    }

    private func updateImageBackground() {
        imageView.backgroundColor = isDarkMark && traitCollection.userInterfaceStyle == .dark ? .white : .clear
    }

    private func scheduleFetch(for tabID: UUID, address: URL, favicons: FaviconAssets) {
        guard fetchedTarget?.tabID != tabID || fetchedTarget?.address != address else { return }
        cancelPendingFetch()
        fetchedTarget = (tabID, address)
        fetchTask = Task { [weak favicons] in
            // A page that opens brings its own icon.
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            await favicons?.fetchIcon(of: tabID, at: address)
        }
    }

    private static func fallbackSymbol(for nativeView: NativeView?) -> String {
        switch nativeView {
        case .ask?: "sparkles"
        case .settings?: "gearshape"
        case .gettingStarted?: "compass.drawing"
        default: "globe"
        }
    }

    private static func roundedFont(size: CGFloat) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: .medium)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}

/// Calm native card preview for `Ask` tabs that have no cached web snapshot.
private final class OrbitMobileAskCardPreview: UIView {
    // MARK: - Variables

    private let headerBackdrop = UIView()
    private let headerIcon = UIImageView()
    private let headerLabel = UILabel()
    private let hairline = UIView()
    private let badge = UIView()
    private let badgeIcon = UIImageView()
    private let titleLabel = UILabel()
    private let firstSkeleton = UIView()
    private let secondSkeleton = UIView()

    // MARK: - Initializers

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = OrbitMobileTokens.cardSurface

        addSubview(headerBackdrop)
        headerIcon.image = UIImage(
            systemName: "sparkles",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        headerIcon.contentMode = .scaleAspectFit
        headerBackdrop.addSubview(headerIcon)

        headerLabel.text = String(localized: "Agents")
        headerLabel.font = .preferredFont(forTextStyle: .caption2).withWeight(.semibold)
        headerLabel.textColor = .secondaryLabel
        headerBackdrop.addSubview(headerLabel)

        hairline.backgroundColor = .separator
        hairline.alpha = 0.35
        addSubview(hairline)

        badge.layer.cornerCurve = .continuous
        addSubview(badge)

        badgeIcon.image = UIImage(
            systemName: "sparkles",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium))
        badgeIcon.contentMode = .center
        badge.addSubview(badgeIcon)

        titleLabel.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        for bar in [firstSkeleton, secondSkeleton] {
            bar.backgroundColor = .quaternarySystemFill
            bar.layer.cornerCurve = .continuous
            addSubview(bar)
        }

        applyTint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.applyTint() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions

    func configure(title: String) {
        let generic = String(localized: "Agents")
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        titleLabel.text = trimmed.isEmpty || trimmed == generic ? String(localized: "Ask Ohm") : trimmed
        setNeedsLayout()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        applyTint()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 1 else { return }
        let headerHeight: CGFloat = min(30, h * 0.16)
        headerBackdrop.frame = CGRect(x: 0, y: 0, width: w, height: headerHeight)
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let iconSide: CGFloat = 14
        let inset: CGFloat = 12
        let labelSize = headerLabel.sizeThatFits(
            CGSize(width: max(0, w - inset * 2 - iconSide - 5), height: headerHeight))
        headerIcon.frame = CGRect(
            x: isRTL ? w - inset - iconSide : inset,
            y: (headerHeight - iconSide) / 2,
            width: iconSide, height: iconSide)
        headerLabel.frame = CGRect(
            x: isRTL ? headerIcon.frame.minX - 5 - labelSize.width : headerIcon.frame.maxX + 5,
            y: (headerHeight - labelSize.height) / 2,
            width: labelSize.width, height: labelSize.height)
        hairline.frame = CGRect(x: 0, y: headerHeight, width: w, height: 0.5)

        let bodyTop = headerHeight
        let bodyHeight = max(0, h - bodyTop)
        let badgeSize = min(44, max(32, min(w, bodyHeight) * 0.24))
        let maxTextWidth = max(40, w - 28)
        let titleHeight = min(42, ceil(titleLabel.sizeThatFits(CGSize(width: maxTextWidth, height: 48)).height))
        let skeletonGap: CGFloat = 6
        let skeletonHeight: CGFloat = 7
        let totalHeight = badgeSize + 10 + titleHeight + 12 + skeletonHeight * 2 + skeletonGap
        var y = bodyTop + max(10, (bodyHeight - totalHeight) / 2)

        badge.frame = CGRect(x: (w - badgeSize) / 2, y: y, width: badgeSize, height: badgeSize)
        badge.layer.cornerRadius = badgeSize / 2
        badgeIcon.frame = badge.bounds
        y += badgeSize + 10

        titleLabel.frame = CGRect(x: (w - maxTextWidth) / 2, y: y, width: maxTextWidth, height: titleHeight)
        y += titleHeight + 12

        let lineOneWidth = min(maxTextWidth, w * 0.58)
        let lineTwoWidth = min(maxTextWidth, w * 0.42)
        firstSkeleton.frame = CGRect(x: (w - lineOneWidth) / 2, y: y, width: lineOneWidth, height: skeletonHeight)
        firstSkeleton.layer.cornerRadius = skeletonHeight / 2
        y += skeletonHeight + skeletonGap
        secondSkeleton.frame = CGRect(x: (w - lineTwoWidth) / 2, y: y, width: lineTwoWidth, height: skeletonHeight)
        secondSkeleton.layer.cornerRadius = skeletonHeight / 2
    }

    private func applyTint() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let resolvedTint = tintColor.resolvedColor(with: traitCollection)
        // An accent over a dark ground turns it brown.
        headerBackdrop.backgroundColor =
            isDark ? UIColor(OrbitGround.popover(for: .dark)) : resolvedTint.withAlphaComponent(0.06)
        badge.backgroundColor =
            isDark ? UIColor(OrbitGround.popover(for: .dark)) : resolvedTint.withAlphaComponent(0.12)
        headerIcon.tintColor = resolvedTint
        badgeIcon.tintColor = resolvedTint
    }
}

extension UIFont {
    fileprivate func withWeight(_ weight: UIFont.Weight) -> UIFont {
        var traits = fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any] ?? [:]
        traits[.weight] = weight
        return UIFont(descriptor: fontDescriptor.addingAttributes([.traits: traits]), size: pointSize)
    }
}
