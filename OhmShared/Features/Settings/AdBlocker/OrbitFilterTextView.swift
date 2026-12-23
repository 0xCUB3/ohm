import SwiftUI

/// Filter rules as plain text: a list's own to read, or the person's to edit,
/// with each part of a rule in its color and the rules Ohm can't use in red.
/// Only what is on screen is colored, so a list of any length opens at once.
@MainActor
struct OrbitFilterTextView {
    // MARK: - Types

    /// Colors the fragments the text view is about to draw.
    @MainActor
    final class Coordinator: NSObject {
        var parent: OrbitFilterTextView
        weak var layoutManager: NSTextLayoutManager?
        /// The lines Ohm can't use, counted from one.
        var problemLines: Set<Int> = []

        init(parent: OrbitFilterTextView) { self.parent = parent }

        func color(_ manager: NSTextLayoutManager, _ fragment: NSTextLayoutFragment) {
            guard let content = manager.textContentManager as? NSTextContentStorage,
                let storage = content.textStorage
            else { return }
            let start = content.offset(
                from: content.documentRange.location, to: fragment.rangeInElement.location)
            let length = fragment.textElement?.elementRange.map {
                content.offset(from: $0.location, to: $0.endLocation)
            }
            guard let length, start + length <= storage.length else { return }
            let line = (storage.string as NSString).substring(with: NSRange(location: start, length: length))
            let isProblem = !problemLines.isEmpty && problemLines.contains(lineNumber(at: start, in: storage.string))
            for (range, color) in isProblem
                ? [(NSRange(location: 0, length: length), OrbitFilterRuleColor.problem)] : Self.parts(of: line)
            {
                guard
                    let from = content.location(content.documentRange.location, offsetBy: start + range.location),
                    let to = content.location(from, offsetBy: range.length),
                    let textRange = NSTextRange(location: from, end: to)
                else { continue }
                manager.addRenderingAttribute(.foregroundColor, value: color.platformColor, for: textRange)
            }
        }

        private func lineNumber(at offset: Int, in text: String) -> Int {
            text.utf16.prefix(offset).reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
        }

        /// The parts of a rule that have a color of their own.
        static func parts(of line: String) -> [(NSRange, OrbitFilterRuleColor)] {
            let text = line as NSString
            let whole = NSRange(location: 0, length: text.length)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("!") || trimmed.hasPrefix("[") || trimmed.hasPrefix("# ") {
                return [(whole, .comment)]
            }
            for separator in ["#@#", "#?#", "#$#", "##"] {
                let found = text.range(of: separator)
                guard found.location != NSNotFound else { continue }
                return [
                    (NSRange(location: 0, length: found.location), .site),
                    (found, separator == "#@#" ? .exception : .separator),
                ]
            }
            var parts: [(NSRange, OrbitFilterRuleColor)] = trimmed.hasPrefix("@@") ? [(whole, .exception)] : []
            let options = text.range(of: "$", options: .backwards)
            if options.location != NSNotFound, options.location > 0 {
                parts.append((NSRange(location: options.location, length: text.length - options.location), .option))
            }
            return parts
        }

        /// Takes the text as the person left it.
        func changed(to text: String) {
            parent.text = text
            recolor()
        }

        /// Colors what is on screen afresh; the rest is colored as it comes.
        func recolor() {
            guard let layoutManager else { return }
            layoutManager.invalidateRenderingAttributes(for: layoutManager.documentRange)
            let viewport = layoutManager.textViewportLayoutController
            let bottom = viewport.viewportBounds.maxY
            layoutManager.enumerateTextLayoutFragments(
                from: viewport.viewportRange?.location, options: .ensuresLayout
            ) { fragment in
                color(layoutManager, fragment)
                return fragment.layoutFragmentFrame.maxY < bottom
            }
            viewport.layoutViewport()
        }
    }

    // MARK: - Variables

    @Binding var text: String
    var isEditable = true
    var problems: [FilterProblem] = []
    /// The line to show and select, which goes once it is shown.
    @Binding var shownLine: Int?

    // MARK: - Initializers

    init(text: Binding<String>, problems: [FilterProblem], shownLine: Binding<Int?>) {
        _text = text
        _shownLine = shownLine
        self.problems = problems
    }

    /// `text`, to read alone.
    init(reading text: String) {
        _text = .constant(text)
        _shownLine = .constant(nil)
        isEditable = false
    }

    // MARK: - Actions - Representing

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func prepare(_ manager: NSTextLayoutManager?, _ coordinator: Coordinator) {
        coordinator.layoutManager = manager
        manager?.renderingAttributesValidator = { [weak coordinator] manager, fragment in
            MainActor.assumeIsolated { coordinator?.color(manager, fragment) }
        }
    }

    /// Brings `coordinator` up to date, and answers the range of the line to show.
    func update(_ coordinator: Coordinator) -> NSRange? {
        coordinator.parent = self
        let lines = Set(problems.map(\.line))
        if coordinator.problemLines != lines {
            coordinator.problemLines = lines
            coordinator.recolor()
        }
        guard let shownLine else { return nil }
        Task { self.shownLine = nil }
        let text = text as NSString
        var range = NSRange(location: 0, length: 0)
        for _ in 0..<shownLine where NSMaxRange(range) < text.length || range.location == 0 {
            range = text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
        }
        return range
    }
}

/// What a part of a rule is, which gives it its color on each platform.
enum OrbitFilterRuleColor {
    case comment, site, separator, exception, option, problem
}
