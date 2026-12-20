import AppKit

@MainActor
struct BrowserPagePoolWindowRuntime {
    let browser: BrowserStore
    let pages: BrowserPagePool
}
