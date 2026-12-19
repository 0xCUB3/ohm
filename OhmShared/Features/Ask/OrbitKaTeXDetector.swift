import Foundation

/// Fast, currency-safe detector deciding whether a Markdown reply contains LaTeX math
/// worth rendering through the offline KaTeX engine (keeps plain-text replies 100% native
/// SwiftUI and avoids WebKit helpers at launch).
enum OrbitKaTeXDetector {
    // MARK: - Actions

    static func containsMath(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if text.contains("$$")
            || text.contains("\\(")
            || text.contains("\\[")
            || text.contains("\\begin{")
        {
            return true
        }
        // Check for balanced inline `$...$` while ignoring currency like `$1,399` and `$420`.
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i] == "$", i == 0 || chars[i - 1] != "\\" {
                let start = i + 1
                if start < chars.count, !chars[start].isWhitespace, chars[start] != "$" {
                    var j = start
                    while j < chars.count {
                        if chars[j] == "\n" { break }
                        if chars[j] == "$", chars[j - 1] != "\\", !chars[j - 1].isWhitespace {
                            let inner = String(chars[start..<j])
                            if !looksLikeCurrencySpan(inner) {
                                return true
                            }
                            i = j
                            break
                        }
                        j += 1
                    }
                }
            }
            i += 1
        }
        return false
    }

    private static func looksLikeCurrencySpan(_ inner: String) -> Bool {
        guard let first = inner.first, first.isNumber else { return false }
        // Currency spans start with a price digit and contain prose words (e.g. "1,399 and the ThinkPad costs ").
        let hasLaTeXCommand =
            inner.contains("\\") || inner.contains("^") || inner.contains("_")
            || inner.contains("=") || inner.contains("<") || inner.contains(">") || inner.contains("+")
        if hasLaTeXCommand { return false }
        return inner.contains(" ") || inner.contains(",")
    }
}
