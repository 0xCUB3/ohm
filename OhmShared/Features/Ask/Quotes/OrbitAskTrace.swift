import Foundation
import OhmCore

/// The texts of one part of a turn read as one, as `ChatQuote.folded(_:)` has them, and where in them each letter is.
@MainActor
struct OrbitAskTrace {
    // MARK: - Variables

    let views: [OrbitAskTextView]
    private(set) var units: [UInt16] = []
    /// The view each unit is in, and the place there. An equation's or a marker's letters all have its place.
    private var places: [(view: Int, at: Int)] = []

    // MARK: - Initializers

    init(_ views: [OrbitAskTextView]) {
        self.views = views
        var isAfterSpace = false
        for (view, text) in views.map(\.storage).enumerated() {
            isAfterSpace = true
            let string = text.string as NSString
            text.enumerateAttribute(.orbitSource, in: NSRange(location: 0, length: text.length)) { source, range, _ in
                let words = Array((source as? String ?? string.substring(with: range)).utf16)
                for (index, unit) in words.enumerated() {
                    guard !Self.isSpace(unit) else {
                        isAfterSpace = true
                        continue
                    }
                    let place = (view: view, at: range.location + (source == nil ? index : 0))
                    if isAfterSpace, !units.isEmpty {
                        units.append(0x20)
                        places.append(place)
                    }
                    isAfterSpace = false
                    units.append(unit)
                    places.append(place)
                }
            }
        }
    }

    // MARK: - Actions

    /// The units of what is selected, given as each view's own range.
    func range(of selected: [NSRange?]) -> Range<Int>? {
        func isSelected(_ index: Int) -> Bool {
            units[index] != 0x20 && selected[places[index].view]?.contains(places[index].at) == true
        }
        guard let first = units.indices.first(where: isSelected), let last = units.indices.last(where: isSelected)
        else { return nil }
        return first..<(last + 1)
    }

    /// What each view has of `range`.
    func parts(of range: Range<Int>) -> [(view: OrbitAskTextView, range: NSRange)] {
        views.enumerated().compactMap { index, view in
            let places = places[range].lazy.filter { $0.view == index }.map(\.at)
            guard let first = places.first, let last = places.last else { return nil }
            return (view, NSRange(location: first, length: last - first + 1))
        }
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        unit < 0x80
            ? unit == 0x20 || (0x09...0x0D).contains(unit) : Unicode.Scalar(unit)?.properties.isWhitespace == true
    }
}
