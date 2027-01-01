import AppKit
import Foundation

// MARK: - Types

/// What a page took down of itself before the person moved it to another
/// engine: where its document was scrolled and, for an engine that takes its
/// view away at once, a picture of it.
struct BrowserPageEngineDeparture {
    let address: URL?
    /// The document the page showed, by its count of commits. Another one
    /// voids the rest.
    let document: Int
    let scroll: CGPoint?
    let picture: NSImage?
}

/// The page's moves between engines as the person sees them: the rows that
/// offer one, and what stays in place while one happens. The core decides
/// where a page goes; see `RehostPage`.
extension BrowserPage {
    // MARK: - Static Variables

    /// How long a move waits for the page to say where it is scrolled and for
    /// a picture of it. A page too busy to answer moves without them.
    private static let departureLimit: Duration = .milliseconds(300)
    /// How long the new document has to grow long enough to scroll where the
    /// old one was.
    private static let arrivalLimit: Duration = .seconds(1)
    /// How long a page that painted has to draw the frames after that, and how
    /// long the window takes to show them.
    private static let drawingLimit: Duration = .milliseconds(300)
    private static let presentationDelay: Duration = .milliseconds(50)
    /// The longest the old engine's picture stays over a page that never
    /// commits, such as one whose server does not answer.
    private static let coverLimit: Duration = .seconds(10)

    // MARK: - Actions - Choosing

    /// Runs `choice`, a row of the page's engine menu.
    func choose(_ choice: MenuChoice) {
        Task {
            await prepareToLeaveEngine()
            corePage.choose(choice)
            engineChoiceRevision &+= 1
        }
    }

    /// Moves the page alone to `engine`. False when the core refused it, or when the page no longer shows
    /// `document`, which a choice made for one document names.
    func move(to engine: EngineKind, from document: Int? = nil) async -> Bool {
        await prepareToLeaveEngine()
        guard document == nil || document == committedNavigationCount else { return false }
        return corePage.move(to: engine)
    }

    /// Notes what the page keeps across the move the person is about to make.
    private func prepareToLeaveEngine() async {
        let address = live.displayURL
        let document = committedNavigationCount
        async let scroll = scrollPosition()
        async let picture = pictureForDeparture()
        engineDeparture = await BrowserPageEngineDeparture(
            address: address, document: document, scroll: scroll, picture: picture)
    }

    private func scrollPosition() async -> CGPoint? {
        guard
            let json = await enginePage.evaluate(
                "return [window.scrollX, window.scrollY]", in: .agent, timeout: Self.departureLimit)?.json,
            let position = try? JSONDecoder().decode([Double].self, from: Data(json.utf8)), position.count == 2,
            position != [0, 0]
        else { return nil }
        return CGPoint(x: position[0], y: position[1])
    }

    /// A picture of the page as its window shows it, for an engine whose view
    /// goes as the page leaves; nil for any other.
    private func pictureForDeparture() async -> NSImage? {
        guard !engineAdapter.leavesViewBehind, isPresentedInWindow else { return nil }
        let size = viewportSize
        let png: Data? = await Self.departureLimit.awaitAnswer { enginePage.capture(completion: $0) }
        let picture = png.flatMap(NSImage.init(data:))
        picture?.size = size
        return picture
    }

    private var isPresentedInWindow: Bool {
        guard let host = nativeView.superview as? BrowserWebHostView else { return false }
        return host.presentation == .presented && host.window?.isVisible == true
    }

    // MARK: - Actions - Moving

    /// Covers the page's place with what it shows now, before its engine
    /// takes its view down. Nil when no window shows it or there is nothing
    /// to show.
    func coverForMove() -> BrowserPageEngineCover? {
        guard isPresentedInWindow, let host = nativeView.superview as? BrowserWebHostView else { return nil }
        let picture = engineDeparture.flatMap { $0.document == committedNavigationCount ? $0.picture : nil }
        guard picture != nil || engineAdapter.leavesViewBehind else { return nil }
        let cover = BrowserPageEngineCover(picture: picture, toolbarAccent: toolbarAccent)
        host.cover(with: cover)
        if picture == nil { engineAdapter.leaveView(in: cover) }
        return cover
    }

    /// The page moved to a new engine under `cover`, which goes once the page
    /// painted there, or after a while whatever happened.
    func arriveOnNewEngine(under cover: BrowserPageEngineCover?) {
        engineCover = engineAdapter.canDraw ? cover : nil
        enginePlacement = nil
        guard let cover = engineCover else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.coverLimit)
            guard self?.engineCover === cover else { return }
            self?.engineCover = nil
        }
    }

    /// The page's document committed. The first one after a move scrolls
    /// where the old engine showed the same page, unless the person got there
    /// first.
    func placeAfterMove() {
        guard let departure = engineDeparture else { return }
        engineDeparture = nil
        guard departure.document < committedNavigationCount, engineMoveDocument == departure.document,
            let scroll = departure.scroll, let address = departure.address, let url = pageEngine.currentURL,
            SamePage.restoresArchivedState(archivedURL: address, tabURL: url)
        else { return }
        let page = enginePage
        enginePlacement = Task { [weak self] in
            _ = await page.evaluate(
                Self.placement(at: scroll), in: .agent, timeout: Self.arrivalLimit + .milliseconds(500))
            self?.enginePlacement = nil
            self?.liftEngineCover()
        }
    }

    /// Shows the page itself once it has painted and is where it was. An
    /// engine says it painted before the window draws that, so the cover
    /// stays until the page has drawn two more frames and the window has had
    /// time to show them.
    func liftEngineCover() {
        guard let cover = engineCover, hasPaintedContent, enginePlacement == nil else { return }
        let page = enginePage
        Task { [weak self] in
            _ = await page.evaluate(
                "await new Promise(drawn => requestAnimationFrame(() => requestAnimationFrame(drawn)))",
                in: .agent, timeout: Self.drawingLimit)
            try? await Task.sleep(for: Self.presentationDelay)
            guard self?.engineCover === cover else { return }
            self?.engineCover = nil
        }
    }

    /// Scrolls to `position` as soon as the document reaches that far, and as
    /// far as it goes once the time is up. The person's own input ends it.
    private static func placement(at position: CGPoint) -> String {
        """
        const [x, y] = [\(Double(position.x)), \(Double(position.y))];
        const end = performance.now() + \(arrivalLimit.components.seconds * 1000);
        let left = false;
        const leave = () => { left = true; };
        const inputs = ["wheel", "keydown", "pointerdown"];
        for (const type of inputs) addEventListener(type, leave, { capture: true, passive: true });
        try {
          while (!left) {
            const root = document.scrollingElement;
            const reaches = root && root.scrollHeight - innerHeight >= y - 1 && root.scrollWidth - innerWidth >= x - 1;
            const late = performance.now() >= end;
            if (reaches || late) {
              scrollTo({ left: x, top: y, behavior: "instant" });
              return reaches;
            }
            await new Promise(next => setTimeout(next, 16));
          }
          return false;
        } finally {
          for (const type of inputs) removeEventListener(type, leave, { capture: true });
        }
        """
    }
}
