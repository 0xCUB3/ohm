import Foundation
import NaturalLanguage

/// Which language a page is in, from its own words before what it declares,
/// since many pages declare the language of their template.
enum BrowserPageLanguage {
    // MARK: - Static Variables

    /// Fewer characters than this say too little for a guess.
    private static let shortestSample = 40
    private static let leastConfidence = 0.6

    // MARK: - Actions

    /// The language of `sample`, as an identifier, or nil when neither its
    /// words nor the page say. Reading that many words takes a while, so it
    /// never happens on the main thread, which has the page's arrival to draw.
    @concurrent static func identifier(of sample: BrowserTranslationDocument.Sample) async -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample.text)
        if sample.text.count >= shortestSample,
            let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
            language != .undetermined, confidence >= leastConfidence
        {
            return language.rawValue
        }
        let declared = sample.declaredLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        return declared.isEmpty ? nil : declared
    }
}
