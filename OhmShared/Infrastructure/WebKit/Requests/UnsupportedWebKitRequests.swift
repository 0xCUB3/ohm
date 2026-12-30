/// WebKit declines these requests. Media sessions, Picture in Picture, notifications and icons
/// use Ohm's own bridges, and WebKit handles screen sharing through its own prompt.
protocol WebKitDeclinedRequest: PageRequest where Answer == Bool {}

extension WebKitDeclinedRequest {
    @MainActor func answer(on pages: WebKitEnginePages) -> Bool { false }
}

extension ActivateMediaSession: WebKitDeclinedRequest {}
extension AnswerInfoBar: WebKitDeclinedRequest {}
extension AnswerProfileNotification: WebKitDeclinedRequest {}
extension AnswerWebNotification: WebKitDeclinedRequest {}
extension ChooseShareSource: WebKitDeclinedRequest {}
extension EnterPictureInPicture: WebKitDeclinedRequest {}
extension MuteMediaSession: WebKitDeclinedRequest {}
extension ObserveAudioSpectrum: WebKitDeclinedRequest {}
extension PerformMediaAction: WebKitDeclinedRequest {}
extension RefreshPageIcon: WebKitDeclinedRequest {}
extension ShowBlockedPopups: WebKitDeclinedRequest {}
extension StopTabSharing: WebKitDeclinedRequest {}

/// Only Chromium's binding receives these requests. Reaching WebKit is a routing error.
protocol ChromiumOnlyRequest: PageRequest {}

extension ChromiumOnlyRequest {
    @MainActor func answer(on pages: WebKitEnginePages) -> Answer {
        preconditionFailure("WebKit answers no \(Self.self).")
    }
}

extension AddContentScript: ChromiumOnlyRequest {}
extension EvaluateContentScript: ChromiumOnlyRequest {}
extension ExtensionIcons: ChromiumOnlyRequest {}
extension HasSidePanel: ChromiumOnlyRequest {}
extension HidePage: ChromiumOnlyRequest {}
extension PageExtensions: ChromiumOnlyRequest {}
extension PageIcon: ChromiumOnlyRequest {}
extension PinnedExtensions: ChromiumOnlyRequest {}
extension RefreshStoreListing: ChromiumOnlyRequest {}
extension ShowPage: ChromiumOnlyRequest {}
extension WatchPage: ChromiumOnlyRequest {}
