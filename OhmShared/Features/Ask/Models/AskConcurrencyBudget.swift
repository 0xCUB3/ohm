/// How many chats and subagents this Mac runs at once before it counts as busy and hands work to another Mac: more
/// with more memory, fewer while the system is short of it, and never none, so work under way can finish.
///
/// `gdp-wired` compiles this file by itself and reads instance methods over plain values, so it names no other type.
/// The tiers cover every amount of memory, rise with it at each pressure, and fall as pressure rises.
struct AskConcurrencyBudget {
    // gdp: law Always a few turns and never a flood: 2 <= result && result <= 12
    // gdp: law Calm tiers rise with memory: (!isWarning && !isCritical) implies ((physicalMemoryGB <= 16 implies result == 4) && ((physicalMemoryGB > 16 && physicalMemoryGB <= 32) implies result == 6) && ((physicalMemoryGB > 32 && physicalMemoryGB <= 64) implies result == 8) && (physicalMemoryGB > 64 implies result == 12))
    // gdp: law A warning halves each tier: (isWarning && !isCritical) implies ((physicalMemoryGB <= 16 implies result == 2) && ((physicalMemoryGB > 16 && physicalMemoryGB <= 32) implies result == 3) && ((physicalMemoryGB > 32 && physicalMemoryGB <= 64) implies result == 4) && (physicalMemoryGB > 64 implies result == 6))
    // gdp: law Critical pressure leaves two: isCritical implies result == 2
    func turns(physicalMemoryGB: Int, isWarning: Bool, isCritical: Bool) -> Int {
        if isCritical { return 2 }
        let calm = physicalMemoryGB <= 16 ? 4 : physicalMemoryGB <= 32 ? 6 : physicalMemoryGB <= 64 ? 8 : 12
        return isWarning ? max(2, calm / 2) : calm
    }
}
