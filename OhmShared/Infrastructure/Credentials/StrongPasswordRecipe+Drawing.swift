import Foundation

extension StrongPasswordRecipe {
    /// How many draws may fail the recipe's run limit before it gives up.
    private static let maximumDraws = 64

    /// A password made to the recipe from the system's secure random source,
    /// or nil when no draw meets it. The core owns the recipe; the secret
    /// never leaves the native layer that saves and fills it.
    func drawPassword() -> String? {
        let characters = Array(groups.joined())
        let requirements = required.map(Array.init)
        let length = segments * segmentLength
        guard length > 0, !characters.isEmpty, requirements.allSatisfy({ !$0.isEmpty }), requirements.count <= length
        else { return nil }
        for _ in 0..<Self.maximumDraws {
            // The places the required groups take; every other character may
            // come from any group.
            let places = Dictionary(uniqueKeysWithValues: zip((0..<length).shuffled(), requirements))
            let body = (0..<length).map { place in
                let choices = places[place] ?? characters
                return choices[Int.random(in: choices.indices)]
            }
            guard maxConsecutive <= 0 || !Self.hasRun(in: body, beyond: maxConsecutive) else { continue }
            return stride(from: 0, to: length, by: segmentLength)
                .map { String(body[$0..<($0 + segmentLength)]) }
                .joined(separator: separator)
        }
        return nil
    }

    /// Whether one character repeats more than `limit` times in a row.
    private static func hasRun(in characters: [Character], beyond limit: Int) -> Bool {
        guard characters.count > limit else { return false }
        return (0...(characters.count - limit - 1)).contains { start in
            Set(characters[start...(start + limit)]).count == 1
        }
    }
}
