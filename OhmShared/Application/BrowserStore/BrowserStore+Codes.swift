import Foundation

// MARK: - One-time codes

extension BrowserStore {
    /// The code the kept link `link` makes at `date`, or nil when the core
    /// can't make one.
    func oneTimeCode(forLink link: String, at date: Date) -> BrowserOneTimeCode? {
        guard let setup = try? core.query(ParseCodeSetup(text: link)).setup,
            let reading = try? core.query(OneTimeCode(setup: setup, now: date.timeIntervalSince1970))
        else { return nil }
        return BrowserOneTimeCode(
            code: reading.code, validFrom: Date(timeIntervalSince1970: reading.validFrom),
            validUntil: Date(timeIntervalSince1970: reading.validUntil))
    }

    /// The values that put `code` into `fields`: the whole code in one field,
    /// or a character in each of the split fields.
    func spread(_ code: String, into fields: OneTimeCodeFields) -> [BrowserAutofillValue]? {
        (try? core.query(SpreadOneTimeCode(fields: fields, code: code)))?.entries.map {
            BrowserAutofillValue(field: $0.field, value: $0.text)
        }
    }
}
