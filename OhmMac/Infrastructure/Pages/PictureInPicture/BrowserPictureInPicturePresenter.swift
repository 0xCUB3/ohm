import AppKit
import Darwin
import ObjectiveC.runtime

/// Hooks `PIPViewController` so both engines present through Ohm's PiP window (in-process only).
@MainActor
final class BrowserPictureInPicturePresenter {
    // MARK: - Types

    private enum PresentationEngine {
        case webKit
        case chromium
    }

    private struct Presentation {
        let engine: PresentationEngine
        let presenter: NSViewController
        let source: NSViewController
        let window: BrowserPictureInPictureWindow
    }

    private final class PlaybackRecord: NSObject {
        var isPlaying = false
        var report: BrowserPictureInPicturePlayback.Report?
    }

    // MARK: - Static Variables

    private static let shared = BrowserPictureInPicturePresenter()
    private static let delegateSelector = NSSelectorFromString("delegate")
    private static let aspectSelector = NSSelectorFromString("aspectRatio")
    private static let skipSelector = NSSelectorFromString("pipAction:skipInterval:")
    private static let pausedStatus: Double = 0
    private static let liveContentType: Double = 2
    static let installed = shared.install()

    // MARK: - Variables

    private let managed = NSHashTable<NSViewController>.weakObjects()
    private let playback = NSMapTable<NSViewController, PlaybackRecord>.weakToStrongObjects()
    private var active: Presentation?
    private weak var sourcePage: BrowserPage?
    private weak var chromiumAutomaticEntryClient: (any BrowserAutomaticPictureInPictureClient)?
    private var findSourcePage: (NSView) -> BrowserPage? = { _ in nil }
    private var restingFrame: NSRect?

    // MARK: - Actions - App

    static func configure(findSourcePage: @escaping (NSView) -> BrowserPage?) { shared.findSourcePage = findSourcePage }

    static func webKitEntered(from page: BrowserPage) {
        guard shared.active?.engine == .webKit, shared.sourcePage == nil else { return }
        shared.bindSource(page)
    }

    static var automaticallyFloatedPage: BrowserPage? {
        guard let page = shared.sourcePage, let active = shared.active else { return nil }
        switch active.engine {
        case .webKit:
            return (page.pictureInPicture as? BrowserPictureInPicturePageController)?
                .automaticPresentationRequestID != nil ? page : nil
        case .chromium:
            guard let client = shared.chromiumAutomaticEntryClient,
                (page.pictureInPicture as? any BrowserAutomaticPictureInPictureClient) === client
            else { return nil }
            return page
        }
    }

    static func refreshVideoSurface() { shared.active?.window.refreshVideoSurface() }

    // MARK: - Actions - Framework

    private func install() -> Bool {
        guard dlopen("/System/Library/PrivateFrameworks/PIP.framework/Versions/A/PIP", RTLD_LAZY | RTLD_LOCAL) != nil,
            let type = NSClassFromString("PIPViewController")
        else { return false }
        func hook(_ name: String) -> (Selector, Method)? {
            let selector = NSSelectorFromString(name)
            return class_getInstanceMethod(type, selector).map { (selector, $0) }
        }
        guard let (present, entry) = hook("presentViewControllerAsPictureInPicture:"),
            let (dismiss, exit) = hook("dismissViewController:"),
            let (setPlaying, playing) = hook("setPlaying:"),
            let (setAspect, aspect) = hook("setAspectRatio:"),
            class_getInstanceMethod(type, Self.aspectSelector) != nil,
            class_getInstanceMethod(type, Self.delegateSelector) != nil
        else { return false }

        typealias ViewCall = @convention(c) (NSViewController, Selector, NSViewController) -> Void
        let origEntry = unsafeBitCast(method_getImplementation(entry), to: ViewCall.self)
        let origExit = unsafeBitCast(method_getImplementation(exit), to: ViewCall.self)
        replace(
            type, present, entry,
            { [self] presenter, source in
                guard Thread.isMainThread else { return origEntry(presenter, present, source) }
                MainActor.assumeIsolated {
                    if let engine = presentationEngine(for: presenter) {
                        show(source, on: presenter, engine: engine)
                    } else {
                        origEntry(presenter, present, source)
                    }
                }
            } as @convention(block) (NSViewController, NSViewController) -> Void)
        replace(
            type, dismiss, exit,
            { [self] presenter, source in
                guard Thread.isMainThread else { return origExit(presenter, dismiss, source) }
                MainActor.assumeIsolated {
                    if !dismissIfManaged(source, on: presenter) { origExit(presenter, dismiss, source) }
                }
            } as @convention(block) (NSViewController, NSViewController) -> Void)

        typealias PlayingCall = @convention(c) (NSViewController, Selector, Bool) -> Void
        let origPlaying = unsafeBitCast(method_getImplementation(playing), to: PlayingCall.self)
        replace(
            type, setPlaying, playing,
            { [self] presenter, isPlaying in
                origPlaying(presenter, setPlaying, isPlaying)
                if Thread.isMainThread { MainActor.assumeIsolated { updatePlaying(isPlaying, on: presenter) } }
            } as @convention(block) (NSViewController, Bool) -> Void)

        typealias AspectCall = @convention(c) (NSViewController, Selector, NSSize) -> Void
        let origAspect = unsafeBitCast(method_getImplementation(aspect), to: AspectCall.self)
        replace(
            type, setAspect, aspect,
            { [self] presenter, ratio in
                origAspect(presenter, setAspect, ratio)
                if Thread.isMainThread { MainActor.assumeIsolated { window(for: presenter)?.setVideoSize(ratio) } }
            } as @convention(block) (NSViewController, NSSize) -> Void)

        if let (setPlayback, method) = hook("_setPlaybackState:") {
            typealias PlaybackCall = @convention(c) (NSViewController, Selector, NSObject?) -> Void
            let origPlayback = unsafeBitCast(method_getImplementation(method), to: PlaybackCall.self)
            replace(
                type, setPlayback, method,
                { [self] presenter, state in
                    origPlayback(presenter, setPlayback, state)
                    if Thread.isMainThread, let state { MainActor.assumeIsolated { receive(state, on: presenter) } }
                } as @convention(block) (NSViewController, NSObject?) -> Void)
        }
        return true
    }

    private func replace(_ cls: AnyClass, _ selector: Selector, _ method: Method, _ block: Any) {
        class_replaceMethod(cls, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }

    // MARK: - Actions - Presentation

    private func presentationEngine(for presenter: NSViewController) -> PresentationEngine? {
        guard let delegate = delegate(of: presenter) else { return nil }
        if let type = NSClassFromString("OhmPictureInPictureDelegate"), delegate.isKind(of: type) { return .chromium }
        let names = ["WebVideoPresentationInterfaceMacObjC", "WebVideoFullscreenInterfaceMacObjC"]
        return names.contains { name in NSClassFromString(name).map { delegate.isKind(of: $0) } == true }
            ? .webKit : nil
    }

    private func current(_ window: BrowserPictureInPictureWindow?) -> Presentation? {
        guard let active, active.window === window else { return nil }
        return active
    }

    private func show(_ source: NSViewController, on presenter: NSViewController, engine: PresentationEngine) {
        if active?.presenter === presenter, active?.source === source { return }
        if let previous = active { stop(previous) }
        managed.add(presenter)
        let view = source.view
        let inlineWindow = view.window
        let inline = inlineWindow.map { $0.convertToScreen(view.convert(view.bounds, to: nil)) }
        typealias Aspect = @convention(c) (NSViewController, Selector) -> NSSize
        let aspect = unsafeBitCast(presenter.method(for: Self.aspectSelector), to: Aspect.self)(
            presenter, Self.aspectSelector)
        let window = BrowserPictureInPictureWindow(
            videoSize: aspect, restingFrame: restingFrame, sourceScreen: inlineWindow?.screen)
        let record = playback.object(forKey: presenter)
        if let report = record?.report { window.playback.receive(report) }
        window.playback.setPlaying(record?.isPlaying ?? false)
        window.playback.canSeek = delegate(of: presenter)?.responds(to: Self.skipSelector) == true
        active = Presentation(engine: engine, presenter: presenter, source: source, window: window)
        if engine == .chromium {
            chromiumAutomaticEntryClient = BrowserAutomaticPictureInPictureCoordinator.shared.pendingClient
            let pageSelector = NSSelectorFromString("ohmPictureInPicturePageView")
            if view.responds(to: pageSelector),
                let pageView = view.perform(pageSelector)?.takeUnretainedValue() as? NSView
            {
                bindSource(findSourcePage(pageView))
            }
        }
        window.onClose = { [weak self, weak window] in if let self, let active = current(window) { stop(active) } }
        window.onRestore = { [weak self, weak window] in
            if let self, let active = current(window), shouldClose(active) { finish(active) }
        }
        window.onPlayback = { [weak self, weak window] in
            if let self, let active = current(window) { call($0 ? "pipActionPlay:" : "pipActionPause:", on: active) }
        }
        window.onSkip = { [weak self, weak window] in
            if let self, let active = current(window) { skip($0, on: active) }
        }
        // WebKit checks the supplied container is below the presenter's view.
        presenter.view = window.videoContainer
        let reveal: @convention(block) () -> Void = { [weak self, weak window, weak view] in
            guard let window, let view, self?.current(window) != nil else { return }
            window.present(view, from: inline)
        }
        let revealSelector = NSSelectorFromString("setOhmPictureInPictureReveal:")
        if engine == .chromium, view.responds(to: revealSelector) {
            _ = view.perform(revealSelector, with: reveal)
        } else {
            reveal()
        }
        if engine == .chromium {
            let page = sourcePage
            DispatchQueue.main.async { [weak self, weak page] in
                guard self?.current(window) != nil else { return }
                page?.pictureInPicture?.nativePresentationDidChange(isActive: true)
            }
        }
    }

    private func bindSource(_ page: BrowserPage?) {
        sourcePage = page
        active?.window.setSourceSpace(
            page.flatMap {
                $0.host?.browser.spaceModel(
                    matching: BrowserSpaceRuntimeAssignment(spaceID: $0.spaceID, profileID: $0.profileID))
            })
    }

    private func dismissIfManaged(_ source: NSViewController, on presenter: NSViewController) -> Bool {
        guard managed.contains(presenter) else { return false }
        if let active, active.presenter === presenter, active.source === source { finish(active) }
        return true
    }

    private func record(for presenter: NSViewController) -> PlaybackRecord {
        if let existing = playback.object(forKey: presenter) { return existing }
        let created = PlaybackRecord()
        playback.setObject(created, forKey: presenter)
        return created
    }

    private func window(for presenter: NSViewController) -> BrowserPictureInPictureWindow? {
        active?.presenter === presenter ? active?.window : nil
    }

    private func updatePlaying(_ isPlaying: Bool, on presenter: NSViewController) {
        record(for: presenter).isPlaying = isPlaying
        window(for: presenter)?.playback.setPlaying(isPlaying)
    }

    private func receive(_ state: NSObject, on presenter: NSViewController) {
        func number(_ key: String) -> Double? {
            state.responds(to: NSSelectorFromString(key)) ? (state.value(forKey: key) as? NSNumber)?.doubleValue : nil
        }
        guard let status = number("timeControlStatus") else { return }
        let isPlaying = status != Self.pausedStatus
        let duration = number("contentDuration")
        let report = BrowserPictureInPicturePlayback.Report(
            elapsed: number("elapsedTime") ?? 0, rate: number("playbackRate") ?? 1, isPlaying: isPlaying,
            duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            isLive: number("contentType") == Self.liveContentType || duration == .infinity)
        let record = record(for: presenter)
        record.isPlaying = isPlaying
        record.report = report
        window(for: presenter)?.playback.receive(report)
    }

    private func stop(_ presentation: Presentation) {
        call("pipActionStop:", on: presentation)
        if active?.window === presentation.window { finish(presentation) }
    }

    private func finish(_ presentation: Presentation) {
        let page = sourcePage
        active = nil
        sourcePage = nil
        chromiumAutomaticEntryClient = nil
        restingFrame = presentation.window.restingFrame
        presentation.window.dismiss()
        DispatchQueue.main.async { [self, weak page] in
            call("pipDidClose:", on: presentation)
            if presentation.engine == .chromium {
                page?.pictureInPicture?.nativePresentationDidChange(isActive: false)
            }
        }
    }

    // MARK: - Actions - Engine callbacks

    private func delegate(of presenter: NSViewController) -> NSObject? {
        presenter.perform(Self.delegateSelector)?.takeUnretainedValue() as? NSObject
    }

    private func responder(_ selector: Selector, on presentation: Presentation) -> NSObject? {
        guard let delegate = delegate(of: presentation.presenter), delegate.responds(to: selector) else { return nil }
        return delegate
    }

    private func call(_ name: String, on presentation: Presentation) {
        let selector = NSSelectorFromString(name)
        guard let delegate = responder(selector, on: presentation) else { return }
        typealias Callback = @convention(c) (NSObject, Selector, NSViewController) -> Void
        unsafeBitCast(delegate.method(for: selector), to: Callback.self)(delegate, selector, presentation.presenter)
    }

    private func skip(_ interval: TimeInterval, on presentation: Presentation) {
        guard let delegate = responder(Self.skipSelector, on: presentation) else { return }
        typealias Callback = @convention(c) (NSObject, Selector, NSViewController, Double) -> Void
        unsafeBitCast(delegate.method(for: Self.skipSelector), to: Callback.self)(
            delegate, Self.skipSelector, presentation.presenter, interval)
    }

    private func shouldClose(_ presentation: Presentation) -> Bool {
        let selector = NSSelectorFromString("pipShouldClose:")
        guard let delegate = responder(selector, on: presentation) else { return true }
        typealias Callback = @convention(c) (NSObject, Selector, NSViewController) -> Bool
        return unsafeBitCast(delegate.method(for: selector), to: Callback.self)(
            delegate, selector, presentation.presenter)
    }
}
