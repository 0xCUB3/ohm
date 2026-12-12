import AppKit

extension BrowserTabPictures {
    func image(of tabID: UUID) -> NSImage? {
        pictures[tabID].flatMap { NSImage(data: $0.data) }
    }
}
