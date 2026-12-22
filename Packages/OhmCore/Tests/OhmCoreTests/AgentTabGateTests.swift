import Testing

@testable import OhmCore

@Suite("AgentTabGate invariants")
struct AgentTabGateTests {
    /// The gate as its booleans, so states can be told apart.
    private struct State: Hashable {
        let bits: [Bool]

        init(_ gate: AgentTabGate) {
            bits = [
                gate.isOwn, gate.isGranted, gate.personAskedToSee, gate.isTakenOut, gate.readByAgent,
                gate.usedByAgent, gate.shownByAgent,
            ]
        }
    }

    @Test("Its three laws hold in every state any run of calls can reach, and an answer is yes only when it happened")
    func lawsHoldEverywhere() {
        var found: [State: AgentTabGate] = [State(AgentTabGate()): AgentTabGate()]
        var next = [AgentTabGate()]
        var allowed: Set<String> = []
        var refused: Set<String> = []
        while let gate = next.popLast() {
            #expect(!gate.usedByAgent || gate.isOwn || gate.isGranted)
            #expect(!(gate.readByAgent || gate.usedByAgent) || !gate.isTakenOut)
            #expect(!gate.shownByAgent || gate.personAskedToSee)

            var after: [AgentTabGate] = []
            let calls: [(String, (inout AgentTabGate) -> Bool, (AgentTabGate) -> Bool)] = [
                ("read", { $0.read() }, \.readByAgent), ("use", { $0.use() }, \.usedByAgent),
                ("show", { $0.show() }, \.shownByAgent),
            ]
            for (name, call, happened) in calls {
                var changed = gate
                if call(&changed) {
                    #expect(happened(changed), "\(name) said yes")
                    allowed.insert(name)
                } else {
                    #expect(changed == gate, "\(name) refused but changed the gate")
                    refused.insert(name)
                }
                after.append(changed)
            }
            for mask in 0..<16 {
                var changed = gate
                changed.look(
                    isOwn: mask & 1 != 0, isGranted: mask & 2 != 0, personAskedToSee: mask & 4 != 0,
                    isTakenOut: mask & 8 != 0)
                after.append(changed)
            }
            for gate in after where found.updateValue(gate, forKey: State(gate)) == nil { next.append(gate) }
        }
        // Every look is reached, and each call is both allowed and refused somewhere, so the walk tests something.
        #expect(Set(found.keys.map { Array($0.bits.prefix(4)) }).count == 16)
        #expect(allowed == ["read", "use", "show"] && refused == allowed)
    }
}
