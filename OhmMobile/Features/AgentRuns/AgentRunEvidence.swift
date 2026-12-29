/// What it takes for a report to change what is known of a run.
struct AgentRunEvidence {
    // MARK: - Actions

    /// Whether a run stays as it was known, whatever its Mac's report says or leaves out: `heard` says there is one,
    /// `newer` that it was written since the run began, and `told` that it has the very same turn.
    // gdp: law unlinked_mac_ends: !linked implies !result
    // gdp: law silence_never_ends: (linked && !heard) implies result
    // gdp: law older_report_never_ends: (linked && !newer && !told) implies result
    // gdp: law newer_report_wins: (heard && newer) implies !result
    // gdp: law told_turn_wins: (heard && told) implies !result
    func keeps(linked: Bool, heard: Bool, newer: Bool, told: Bool) -> Bool {
        if !linked { return false }
        if !heard { return true }
        return !newer && !told
    }
}
