import Foundation

/// Whether a turn that a quit or crash cut short may go on by itself, and how often. Every claim is one automatic
/// attempt, spent before the turn starts, so a turn that takes Ohm down with it runs out of them.
struct AskRestartRecovery: Sendable, Equatable {
    // MARK: - Variables

    private(set) var attempts = 0
    private(set) var isClaimed = false

    // MARK: - Initializers

    init(attempts: Int = 0) {
        self.attempts = min(max(attempts, 0), 2)
    }

    // MARK: - Actions

    // gdp: law Never more than two attempts: attempts <= 2
    // gdp: law Resuming takes Ask's leave: result implies isAllowed
    // gdp: law A paired Mac's chat never resumes here: result implies isLocal
    // gdp: law A private or locked Space never resumes: result implies isOpen
    // gdp: law What waited for the person keeps waiting: result implies !awaitedPerson
    // gdp: law Only a turn a quit cut short resumes: result implies isInterrupted
    // gdp: law A settled chat stays settled: result implies !isRetired
    // gdp: law Nothing older than half an hour resumes: result implies (age >= 0 && age <= 1800)
    // gdp: law Every resume is counted: result implies attempts >= 1
    // gdp: law A repeated attempt cools down first: (result && attempts >= 2) implies (sinceAttempt >= 10 && sinceAttempt <= 900)
    // gdp: law A resume claims its turn: result implies isClaimed

    /// Spends one attempt on the turn, or answers false. Times are in seconds: `age` since the turn was cut short, and
    /// `sinceAttempt` since the last automatic attempt, which counts only once there was one.
    mutating func claim(
        isAllowed: Bool, isLocal: Bool, isOpen: Bool, awaitedPerson: Bool, isInterrupted: Bool, isRetired: Bool,
        age: Int, sinceAttempt: Int
    ) -> Bool {
        if isClaimed || !isAllowed || !isLocal || !isOpen {
            return false
        }
        if awaitedPerson || !isInterrupted || isRetired {
            return false
        }
        if age < 0 || age > 1800 {
            return false
        }
        if attempts > 0 && sinceAttempt < 10 {
            return false
        }
        if sinceAttempt > 900 {
            attempts = 0
        }
        if attempts >= 2 {
            return false
        }
        attempts += 1
        isClaimed = true
        return true
    }
}
