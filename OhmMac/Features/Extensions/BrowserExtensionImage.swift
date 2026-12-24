import AppKit

typealias BrowserExtensionImage = NSImage
typealias BrowserExtensionKeyEvent = NSEvent

extension NSImage {
    var extensionIconData: Data? { tiffRepresentation }
}
