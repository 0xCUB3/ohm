import Foundation

/// Whether this device sends a linked one the next piece of a file, weighed anew for every piece.
///
/// A path is never enough. The file, with its symlinks followed, is one that a reply shows in a chat the device may read
/// at that moment, and is a picture, a video or a sound. A piece that goes on from an earlier one is of the same version;
/// once the file has changed, it starts over.
public struct LinkedFileGate: Sendable, Equatable {
    public private(set) var isChatReadable = false
    public private(set) var isShown = false
    public private(set) var isMedia = false
    public private(set) var isSameVersion = false
    public private(set) var asked = 0
    public private(set) var sends = false
    /// Where in the file the piece starts.
    public private(set) var start = 0

    public init() {}

    // gdp: law Only a chat the device may read gives a file away: sends implies isChatReadable
    // gdp: law Only a file a reply of that chat shows is sent: sends implies isShown
    // gdp: law Only pictures, videos and sounds are sent: sends implies isMedia
    // gdp: law Pieces of two versions are never joined: (start > 0) implies (sends && isSameVersion)
    // gdp: law A piece never skips what wasn't asked for: start <= asked
    // gdp: law What may be sent is sent: (isChatReadable && isShown && isMedia) implies sends

    /// Weighs one piece. Nothing carries over from the last one. Answers whether to send it.
    public mutating func propose(
        isChatReadable: Bool, isShown: Bool, isMedia: Bool, isSameVersion: Bool, offset: Int
    ) -> Bool {
        self.isChatReadable = isChatReadable
        self.isShown = isShown
        self.isMedia = isMedia
        self.isSameVersion = isSameVersion
        if offset >= 0 {
            asked = offset
        } else {
            asked = 0
        }
        if isChatReadable && isShown && isMedia {
            sends = true
            if isSameVersion && offset > 0 {
                start = offset
            } else {
                start = 0
            }
            return true
        }
        sends = false
        start = 0
        return false
    }
}
