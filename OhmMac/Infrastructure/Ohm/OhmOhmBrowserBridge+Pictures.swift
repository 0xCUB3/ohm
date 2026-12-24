import AppKit
import OhmAgentRuntime
import OhmCore
import OhmPageProbe

extension OhmOhmBrowserBridge {
    // MARK: - Actions

    /// Takes the picture without moving or showing the page, once the pictures in it are there, and with every card
    /// number, security code and password in it painted over. A page that changes meanwhile is covered where it was and
    /// where it is.
    func picture(tabID: UUID, fullPage: Bool, ref: String?, selector: String?) async throws -> BrowserPagePicture {
        let page = try page(tabID, reading: true)
        await settle(page)
        let script = PagePart.script(ref: ref, selector: selector)
        guard let place = PagePart(answer: try? await probe(page, timeout: .seconds(6)).evaluate(script)) else {
            throw BrowserBridgeError.scriptError(
                "That element isn't on the page now. Take a new snapshot, or leave out ref and selector.")
        }
        let visit = page.committedNavigationCount
        let scroll = CGPoint(x: place.scroll[0], y: place.scroll[1])
        let view = CGRect(origin: scroll, size: CGSize(width: place.view[0], height: place.view[1]))
        let document = CGRect(x: 0, y: 0, width: place.document[0], height: place.document[1])
        let area = (place.area ?? (fullPage ? document : view)).intersection(document)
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
            !(await showsFilledSecret(tabID, on: page))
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
            } ?? "")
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
