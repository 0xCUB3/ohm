import AppKit
import OhmAgentRuntime
import OhmCore
import OhmPageProbe

extension OhmOhmBrowserBridge {
    // MARK: - Actions

    static func screenshotHeight(forWidth width: Int) -> Int {
        if width <= 500 { return 844 }
        if width <= 900 { return 1024 }
        return 900
    }

    /// Takes the picture without moving or showing the page, once the pictures in it are there, and with every card
    /// number, security code and password in it painted over. A page that changes meanwhile is covered where it was and
    /// where it is.
    func picture(tabID: UUID, fullPage: Bool, ref: String?, selector: String?) async throws -> BrowserPagePicture {
        try await picture(
            tabID: tabID, fullPage: fullPage, ref: ref, selector: selector, viewportWidth: nil, colorScheme: nil)
    }

    /// Takes a picture of `tabID`. When `viewportWidth` or `colorScheme` is given, renders a disposable hidden copy in
    /// the same Space/profile at the requested size and appearance so the user's live visible tab is never disturbed.
    /// Chromium takes no color scheme from its view, so a copy of a Chromium page in another scheme runs in WebKit.
    func picture(
        tabID: UUID, fullPage: Bool, ref: String?, selector: String?, viewportWidth: Int?, colorScheme: String?
    ) async throws -> BrowserPagePicture {
        let normalizedScheme: String?
        if let rawScheme = colorScheme?.trimmingCharacters(in: .whitespacesAndNewlines), !rawScheme.isEmpty {
            let lower = rawScheme.lowercased()
            guard lower == "light" || lower == "dark" else {
                throw AgentDispatchError.invalidArguments("`colorScheme` must be 'light' or 'dark'")
            }
            normalizedScheme = lower
        } else {
            normalizedScheme = nil
        }
        let clampedWidth = viewportWidth.map { min(max($0, 240), 3840) }
        guard clampedWidth != nil || normalizedScheme != nil else {
            let page = try page(tabID, reading: true)
            await settle(page)
            return try await capturePicture(
                of: page, secretTabID: tabID, fullPage: fullPage, part: PagePart.script(ref: ref, selector: selector))
        }
        if ref != nil {
            throw AgentDispatchError.invalidArguments(
                "Element `ref` screenshots cannot be combined with `width` or `colorScheme`; use `selector` instead.")
        }
        let source = try page(tabID, reading: true)
        guard !source.isPrivateBrowsing, let space = locate(tabID)?.0, !application.spaceAccess.isLocked(space) else {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
        guard
            let url = source.live.documentURL ?? source.live.url.flatMap(URL.init(string:)),
            Self.isReadable(url)
        else {
            throw BrowserBridgeError.scriptError("This page cannot be captured in a resized or re-themed copy.")
        }
        let sourceEngine = source.corePage.state?.engine
        let targetSize: CGSize
        if let width = clampedWidth {
            targetSize = CGSize(width: width, height: Self.screenshotHeight(forWidth: width))
        } else {
            targetSize =
                normalWindowModels(over: space).first?.pages.presentationWindow?.contentLayoutRect.size
                ?? NSApp.mainWindow?.contentLayoutRect.size ?? CGSize(width: 1280, height: 800)
        }
        let appearance: NSAppearance? =
            switch normalizedScheme {
            case "dark": NSAppearance(named: .darkAqua)
            case "light": NSAppearance(named: .aqua)
            default: nil
            }
        let pool = normalWindowModels(over: space).first?.pages ?? application.pages
        guard let copyID = hiddenCopies.open(url, in: space, pool: pool, like: source) else {
            throw BrowserBridgeError.navigationFailed(url.absoluteString)
        }
        defer { closeCopy(copyID) }
        if appearance != nil, let opened = hiddenCopies.page(copyID), opened.corePage.state?.engine != .webKit {
            guard await opened.move(to: .webKit), opened.corePage.state?.engine == .webKit else {
                throw BrowserBridgeError.scriptError(
                    "This page runs in Chromium, which can't show a copy in another color scheme, and WebKit can't open it. Leave out `colorScheme`."
                )
            }
            opened.runAtDocumentStart(PageMediaScript.silenceScript)
        }
        let copy = try page(copyID, reading: true)
        if !WebKitPageAgents.configureStage(for: copy.nativeView, size: targetSize, appearance: appearance) {
            copy.nativeView.frame = CGRect(origin: .zero, size: targetSize)
            if let appearance { copy.nativeView.appearance = appearance }
            copy.nativeView.layoutSubtreeIfNeeded()
        }
        await settle(copy)
        _ = try? await probe(copy, timeout: .seconds(2)).evaluateJSON(PageMediaScript.silenceScript)
        // Allow responsive breakpoints and prefers-color-scheme media queries to settle across two paint frames.
        _ = try? await probe(copy, timeout: .seconds(2)).evaluate(
            "new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve('ok'))))")
        return try await capturePicture(
            of: copy, secretTabID: tabID, fullPage: fullPage, part: PagePart.script(ref: nil, selector: selector),
            fallbackNote: appearance != nil && sourceEngine == .chromium && copy.corePage.state?.engine == .webKit
                ? "The live tab uses Chromium. A hidden WebKit copy rendered the requested color scheme." : nil)
    }

    /// The main video as it plays, without waiting for the rest of the page.
    func videoFrame(tabID: UUID) async throws -> BrowserPagePicture {
        try await capturePicture(
            of: page(tabID, reading: true), secretTabID: tabID, fullPage: false, part: PagePart.mainVideoScript,
            isInViewOnly: true)
    }

    /// A picture of the part of `page` the script `part` finds, or with `isInViewOnly` of what is in view of it.
    private func capturePicture(
        of page: BrowserPage, secretTabID: UUID, fullPage: Bool, part script: String, isInViewOnly: Bool = false,
        fallbackNote: String? = nil
    ) async throws -> BrowserPagePicture {
        guard let place = PagePart(answer: try? await probe(page, timeout: .seconds(6)).evaluate(script)) else {
            throw BrowserBridgeError.scriptError(
                "That element isn't on the page now. Take a new snapshot, or leave out ref and selector.")
        }
        let visit = page.committedNavigationCount
        let scroll = CGPoint(x: place.scroll[0], y: place.scroll[1])
        let view = CGRect(origin: scroll, size: CGSize(width: place.view[0], height: place.view[1]))
        let document = CGRect(x: 0, y: 0, width: place.document[0], height: place.document[1])
        let area = (place.area ?? (fullPage ? document : view)).intersection(isInViewOnly ? view : document)
        guard !area.isEmpty, let before = await page.secretFields() else {
            throw BrowserBridgeError.scriptError("The page shows nothing to capture.")
        }
        // What is in view is taken as it looks now, and the rest from the page's document.
        var (data, origin, width): (Data?, CGPoint, CGFloat) = (nil, view.origin, view.width)
        if view.insetBy(dx: -1, dy: -1).contains(area) {
            data = await withCheckedContinuation { continuation in
                page.enginePage.capture { continuation.resume(returning: $0) }
            }
        }
        if data?.isEmpty != false {
            (data, origin, width) = (try? await page.enginePage.export(.png), .zero, document.width)
        }
        guard let data, let after = await page.secretFields(), visit == page.committedNavigationCount,
            !(await showsFilledSecret(secretTabID, on: page))
        else {
            throw BrowserBridgeError.scriptError("The page changed or shows a saved password, so it isn't captured.")
        }
        let secrets = before.boxes(scrolledBy: scroll) + (after == before ? [] : after.boxes(scrolledBy: scroll))
        let picture = await Task.detached(priority: .userInitiated) {
            Self.part(
                area.offsetBy(dx: -origin.x, dy: -origin.y), of: data, pageWidth: width,
                covering: secrets.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) })
        }.value
        guard let picture else { throw BrowserBridgeError.scriptError("The page shows nothing to capture.") }
        let url = page.live.url.flatMap(URL.init(string:))
        let link = url.flatMap { application.browser.core.linkToCopy($0, title: page.live.title).url }
        let isPlace = !fullPage && !place.words.isEmpty
        return BrowserPagePicture(
            data: picture, title: page.live.title,
            address: link.map { link in
                isPlace
                    ? PageReference(page: link, place: .passage(start: place.words, end: nil)).url.absoluteString
                    : link.absoluteString
            } ?? "", engine: page.corePage.state?.engine.name, fallbackNote: fallbackNote)
    }

    /// The part `area` of the picture in `data`, which shows a page `pageWidth` wide, without what is in `secrets`.
    private nonisolated static func part(
        _ area: CGRect, of data: Data, pageWidth: CGFloat, covering secrets: [CGRect]
    ) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let whole = CGImageSourceCreateImageAtIndex(source, 0, nil), pageWidth > 0
        else { return nil }
        let scale = CGFloat(whole.width) / pageWidth
        func pixels(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
        }
        let frame = pixels(area).integral.intersection(CGRect(x: 0, y: 0, width: whole.width, height: whole.height))
        let hidden = secrets.map(pixels).filter { $0.intersects(frame) }
        if hidden.isEmpty, frame.size == CGSize(width: whole.width, height: whole.height) { return data }
        guard !frame.isEmpty, let cut = whole.cropping(to: frame),
            let context = CGContext(
                data: nil, width: cut.width, height: cut.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        for box in hidden {
            context.fill(
                CGRect(
                    x: box.minX - frame.minX, y: CGFloat(cut.height) - (box.maxY - frame.minY), width: box.width,
                    height: box.height))
        }
        let output = NSMutableData()
        guard let picture = context.makeImage(),
            let written = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            written, picture,
            [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale] as CFDictionary)
        return CGImageDestinationFinalize(written) ? output as Data : nil
    }
}
