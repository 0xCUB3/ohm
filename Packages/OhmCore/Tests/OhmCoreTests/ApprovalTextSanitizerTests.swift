import Testing

@testable import OhmCore

@Suite("ApprovalTextSanitizer")
struct ApprovalTextSanitizerTests {
    @Test("Strips bidi overrides, zero-width characters, and controls while preserving newlines and Unicode")
    func stripsHiddenCharactersAndPreservesNewlinesAndUnicode() {
        let raw = "Pay\u{202E} \u{200B}café\u{0007}\nline\t2\r\n日本語\u{2066}!\u{2069}\u{FEFF}"
        #expect(ApprovalTextSanitizer.sanitize(raw) == "Pay café\nline 2 \n日本語!")
    }

    @Test("Truncates sanitized text with character count")
    func boundedTruncatesAfterSanitizing() {
        let raw = "\u{202E}hello\u{200B} world"
        #expect(ApprovalTextSanitizer.bounded(raw, limit: 5) == "hello… [truncated, 11 chars total]")
        #expect(ApprovalTextSanitizer.bounded(raw, limit: 20) == "hello world")
    }
}
