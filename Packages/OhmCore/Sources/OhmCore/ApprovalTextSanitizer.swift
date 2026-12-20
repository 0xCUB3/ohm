public enum ApprovalTextSanitizer {
    public static func sanitize(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0D, 0x2028, 0x2029:
                out.append(" ")
            case 0x0A:
                out.append(scalar)
            case 0x00..<0x20, 0x7F...0x9F,
                0x061C, 0x200B...0x200F,
                0x202A...0x202E, 0x2060,
                0x2066...0x2069, 0xFEFF:
                continue
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    public static func bounded(_ raw: String, limit: Int) -> String {
        let sanitized = sanitize(raw)
        let safeLimit = max(0, limit)
        guard sanitized.count > safeLimit else { return sanitized }
        return "\(sanitized.prefix(safeLimit))… [truncated, \(sanitized.count) chars total]"
    }
}
