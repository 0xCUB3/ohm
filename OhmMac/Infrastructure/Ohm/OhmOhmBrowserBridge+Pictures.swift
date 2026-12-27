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

    /// The main video as it plays, without waiting for the rest of the page. When a safe direct video source with
    /// duration > 6s is available in a non-private, unlocked Space, upgrades to a compact 4-frame timestamped
    /// storyboard contact sheet; otherwise captures the live frame cleanly.
    func videoFrame(tabID: UUID) async throws -> BrowserPagePicture {
        try await mediaPicture(tabID: tabID, aroundSeconds: nil, windowSeconds: 60, storyboardFrames: nil).picture
    }

    func videoStoryboard(
        tabID: UUID, aroundSeconds: Double?, windowSeconds: Double, storyboardFrames: Int?
    ) async throws -> BrowserMediaStoryboard {
        let captured = try await mediaPicture(
            tabID: tabID, aroundSeconds: aroundSeconds, windowSeconds: windowSeconds,
            storyboardFrames: storyboardFrames)
        return BrowserMediaStoryboard(
            picture: captured.picture,
            frameCount: captured.storyboard?.frameCount ?? 1,
            timestamps: captured.storyboard?.timestamps ?? [])
    }

    func transcribeMediaAudioFallback(
        tabID: UUID, aroundSeconds: Double?, windowSeconds: Double, language: String?, maxChars: Int
    ) async throws -> BrowserMediaAudioTranscript? {
        let result = try await transcribeMediaAudio(
            tabID: tabID, aroundSeconds: aroundSeconds, windowSeconds: windowSeconds,
            language: language, maxChars: maxChars)
        return BrowserMediaAudioTranscript(
            status: result.status.rawValue,
            source: result.source,
            language: result.language,
            cues: result.cues,
            isTruncated: result.isTruncated)
    }

    /// Captures the main video as a compact timestamped storyboard contact sheet when a safe direct source is
    /// available (duration > 6s or `storyboardFrames > 1`), falling back to the live DOM frame for `blob:` / MSE.
    func mediaPicture(
        tabID: UUID, aroundSeconds: Double?, windowSeconds: Double, storyboardFrames: Int?
    ) async throws -> (picture: BrowserPagePicture, storyboard: OhmMediaInspector.StoryboardResult?) {
        let targetPage = try page(tabID, reading: true)
        let visit = targetPage.committedNavigationCount
        let pageURL = targetPage.live.documentURL ?? targetPage.live.url.flatMap(URL.init(string:))
        let isPrivate = targetPage.isPrivateBrowsing
        let requestedFrames = storyboardFrames.map { min(max($0, 1), OhmMediaInspector.maxFrameCount) }

        if !isPrivate, let info = await probeDirectMedia(on: targetPage), info.hasVideo {
            let wantsStoryboard =
                (requestedFrames ?? 0) > 1 || (requestedFrames == nil && info.shouldBuildStoryboard)
            if wantsStoryboard, let sourceURL = info.sourceURL, !(await showsFilledSecret(tabID, on: targetPage)) {
                let request = OhmMediaInspector.StoryboardRequest(
                    aroundSeconds: aroundSeconds ?? info.currentTime,
                    windowSeconds: windowSeconds,
                    durationSeconds: info.duration,
                    frameCount: requestedFrames ?? OhmMediaInspector.defaultFrameCount)
                if let sheet = await OhmMediaInspector.storyboard(
                    from: sourceURL,
                    pageOrigin: info.pageOrigin,
                    crossOrigin: info.crossOrigin,
                    isPrivate: isPrivate,
                    allowLocalFile: pageURL?.isFileURL == true,
                    request: request),
                    visit == targetPage.committedNavigationCount,
                    !(await showsFilledSecret(tabID, on: targetPage))
                {
                    let link = pageURL.flatMap {
                        application.browser.core.linkToCopy($0, title: targetPage.live.title).url
                    }
                    return (
                        BrowserPagePicture(
                            data: sheet.jpegData,
                            title: targetPage.live.title,
                            address: link?.absoluteString ?? "",
                            engine: targetPage.corePage.state?.engine.name),
                        sheet
                    )
                }
            }
        }

        let live = try await capturePicture(
            of: targetPage, secretTabID: tabID, fullPage: false, part: PagePart.mainVideoScript,
            isInViewOnly: true)
        let fallbackRequest = OhmMediaInspector.StoryboardRequest(
            aroundSeconds: aroundSeconds ?? 0,
            windowSeconds: windowSeconds,
            frameCount: 1)
        let fallbackSheet = OhmMediaInspector.storyboardFromSingleFrame(
            live.data, timestamp: aroundSeconds, request: fallbackRequest)
        return (live, fallbackSheet)
    }

    /// Runs bounded on-device speech recognition over the page's main direct media audio track without prompting
    /// for permission or writing temporary files. Refuses Private and locked Spaces.
    func transcribeMediaAudio(
        tabID: UUID, aroundSeconds: Double?, windowSeconds: Double, language: String?, maxChars: Int
    ) async throws -> OhmMediaInspector.TranscriptionResult {
        let targetPage = try page(tabID, reading: true)
        guard !targetPage.isPrivateBrowsing else {
            return .empty(.privateBlocked)
        }
        guard let info = await probeDirectMedia(on: targetPage), let sourceURL = info.sourceURL else {
            return .empty(.noAudioTrack)
        }
        let pageURL = targetPage.live.documentURL ?? targetPage.live.url.flatMap(URL.init(string:))
        let request = OhmMediaInspector.TranscriptionRequest(
            aroundSeconds: aroundSeconds ?? info.currentTime,
            windowSeconds: windowSeconds,
            durationSeconds: info.duration,
            language: language,
            maxChars: maxChars)
        let raw = await OhmMediaInspector.transcribeAudioOnDevice(
            from: sourceURL,
            pageOrigin: info.pageOrigin,
            crossOrigin: info.crossOrigin,
            isPrivate: targetPage.isPrivateBrowsing,
            allowLocalFile: pageURL?.isFileURL == true,
            request: request)
        guard raw.status.hasTranscript else { return raw }
        let known = application.vault.recentSecrets(forTab: tabID)
        let redactedCues = raw.cues.map {
            PageTranscript.Cue(at: $0.at, text: SecretRedactor.redact($0.text, knownSecrets: known))
        }
        return OhmMediaInspector.TranscriptionResult(
            status: raw.status,
            source: raw.source,
            language: raw.language,
            cues: redactedCues,
            isTruncated: raw.isTruncated,
            elapsedMs: raw.elapsedMs)
    }

    /// Combined media inspection upgrading missing page captions with on-device speech recognition and upgrading
    /// eligible video frames to a timestamped storyboard contact sheet.
    func inspectMedia(
        tabID: UUID, request: PageMediaMoment.Request, includeFrame: Bool, storyboardFrames: Int? = nil
    ) async throws -> OhmMediaInspector.InspectionResult {
        var moment = try await mediaMoment(tabID: tabID, request)
        var transcriptSource = moment.cues.isEmpty ? "none" : "captions"
        var transcription: OhmMediaInspector.TranscriptionResult?

        let missingCaptions =
            moment.cues.isEmpty
            && (moment.transcriptStatus == .noCaptionTracks || moment.transcriptStatus == .unreadable
                || moment.transcriptStatus == .nothingSaidHere)
        if missingCaptions {
            let fallback = try await transcribeMediaAudio(
                tabID: tabID,
                aroundSeconds: request.around ?? moment.around,
                windowSeconds: request.window,
                language: request.language,
                maxChars: request.maxChars)
            transcription = fallback
            if fallback.status.hasTranscript, !fallback.cues.isEmpty {
                transcriptSource = fallback.source
                moment = PageMediaMoment(
                    url: moment.url,
                    title: moment.title,
                    media: moment.media,
                    around: moment.around,
                    transcriptStatus: .available,
                    language: fallback.language ?? moment.language,
                    cues: fallback.cues,
                    isTruncated: fallback.isTruncated)
            }
        }

        var picture: BrowserPagePicture?
        var storyboard: OhmMediaInspector.StoryboardResult?
        if includeFrame, moment.hasVideo {
            let captured = try await mediaPicture(
                tabID: tabID,
                aroundSeconds: request.around ?? moment.around,
                windowSeconds: request.window,
                storyboardFrames: storyboardFrames)
            picture = captured.picture
            storyboard = captured.storyboard
        }

        return OhmMediaInspector.InspectionResult(
            moment: moment,
            picture: picture,
            storyboard: storyboard,
            transcription: transcription,
            transcriptSource: transcriptSource)
    }

    private func probeDirectMedia(on page: BrowserPage) async -> OhmMediaInspector.DirectMediaInfo? {
        let raw = try? await probe(page, timeout: .seconds(2)).evaluateJSON(OhmMediaInspector.probeDirectMediaScript)
        return OhmMediaInspector.DirectMediaInfo(decoding: raw)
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
