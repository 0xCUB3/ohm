import WebKit

extension MobileBrowserPage {
    // MARK: - Actions - Video

    /// Moves the page's main video to `moment`, answering whether it had one.
    func seekVideo(to moment: OrbitAskVideoMoment) async -> Bool {
        let moved = try? await webView.callAsyncJavaScript(moment.seekScript, contentWorld: .defaultClient)
        return moved as? Bool ?? false
    }
}
