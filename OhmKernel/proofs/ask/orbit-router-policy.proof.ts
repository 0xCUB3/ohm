// Kernel-checked gdp-wired proof for Orbit's 3-piece zero-System-1 AI UX:
// 1. Router confidence & anti-jump selection lock (after Reflex's CommandBar rules)
// 2. Click-after-reorder guard
// 3. Silent text-highlighting invariant (highlight -> quiet dot only, zero AI)
// 4. Zero-idle-chrome invariant for Topbar/Sidebar agent beads
//
// Run:
//   NODE_PATH=~/.bun/install/global/node_modules bun run OhmKernel/proofs/ask/orbit-router-policy.proof.ts

import {
  all,
  any,
  bool,
  nat,
  not,
  oneOf,
  proveSteps,
  rule,
  when,
} from 'gdp-wired'

const Event = oneOf(
  'typeQuery',
  'userPickRow',
  'tieBreakerArrived',
  'clickRow',
  'highlightText',
  'deselectText',
  'submitDot',
  'agentCountsChanged',
)

const orbitRouterRule = rule('OrbitRouterAndDotPolicy')
  .inputs({
    event: Event,
    pickedRow: nat,
    rerankedTopRow: nat,
    topPct: nat,
    secondPct: nat,
    inReorderCooldown: bool,
    runningCount: nat,
    blockedCount: nat,
    unreadDoneCount: nat,
  })
  .state({
    selectedRow: 0,
    userPicked: bool.from(false),
    confidentPick: bool.from(false),
    lastClickCommitted: bool.from(false),
    dotVisible: bool.from(false),
    aiStartedFromDot: bool.from(false),
    beadsVisible: bool.from(false),
  })
  .step(({
    event,
    pickedRow,
    rerankedTopRow,
    topPct,
    secondPct,
    inReorderCooldown,
    runningCount,
    blockedCount,
    unreadDoneCount,
    selectedRow,
    userPicked,
    confidentPick,
    dotVisible,
    beadsVisible,
  }) => {
    const isType = event.is('typeQuery')
    const isUserPick = event.is('userPickRow')
    const isTieBreak = event.is('tieBreakerArrived')
    const isClick = event.is('clickRow')
    const isHighlight = event.is('highlightText')
    const isDeselect = event.is('deselectText')
    const isSubmitDot = event.is('submitDot')
    const isCounts = event.is('agentCountsChanged')

    const meetsConfidence = all(topPct.atLeast(60), topPct.atLeast(secondPct.plus(15)))

    // Anti-jump: typing resets userPicked and picks top row; userPick locks selection;
    // tieBreaker ONLY moves selection if user has NOT picked a row yet.
    const nextUserPicked = all(not(isType), any(isUserPick, userPicked))
    const nextSelected = when(
      isType,
      0,
      when(
        isUserPick,
        pickedRow,
        when(all(isTieBreak, not(userPicked)), rerankedTopRow, selectedRow),
      ),
    )
    const nextConfident = any(
      all(any(isType, isTieBreak), meetsConfidence),
      all(not(any(isType, isTieBreak)), confidentPick),
    )

    // Click right after a reorder is ignored so user never misclicks a shifting row.
    const nextCommitted = all(isClick, not(inReorderCooldown))

    // Highlight shows quiet dot ONLY and NEVER starts AI; AI starts only on explicit submitDot while dotVisible.
    const nextDotVisible = any(
      isHighlight,
      all(not(any(isDeselect, isSubmitDot)), dotVisible),
    )
    const nextAiFromDot = all(isSubmitDot, dotVisible)

    // Topbar/Sidebar beads are visible ONLY when >= 1 agent is working, blocked, or unread-done.
    const hasActiveAgents = any(
      runningCount.gt(0),
      blockedCount.gt(0),
      unreadDoneCount.gt(0),
    )
    const nextBeadsVisible = any(
      all(isCounts, hasActiveAgents),
      all(not(isCounts), beadsVisible),
    )

    return {
      selectedRow: nextSelected,
      userPicked: nextUserPicked,
      confidentPick: nextConfident,
      lastClickCommitted: nextCommitted,
      dotVisible: nextDotVisible,
      aiStartedFromDot: nextAiFromDot,
      beadsVisible: nextBeadsVisible,
    }
  })

const stepLaws = [
  orbitRouterRule.stepLaw(
    'tieBreaker never moves selection once user picked a row',
    (before, after) =>
      all(before.event.is('tieBreakerArrived'), before.userPicked).implies(
        after.selectedRow.eq(before.selectedRow),
      ),
  ),
  orbitRouterRule.stepLaw(
    'click during reorder cooldown never commits',
    (before, after) =>
      all(before.event.is('clickRow'), before.inReorderCooldown).implies(
        not(after.lastClickCommitted),
      ),
  ),
  orbitRouterRule.stepLaw(
    'confidentPick requires >=60% and >=15pt margin over runner-up',
    (before, after) =>
      all(any(before.event.is('typeQuery'), before.event.is('tieBreakerArrived')), after.confidentPick).implies(
        all(before.topPct.atLeast(60), before.topPct.atLeast(before.secondPct.plus(15))),
      ),
  ),
  orbitRouterRule.stepLaw(
    'highlighting text shows the quiet dot and NEVER starts AI',
    (before, after) =>
      before.event.is('highlightText').implies(
        all(after.dotVisible, not(after.aiStartedFromDot)),
      ),
  ),
  orbitRouterRule.stepLaw(
    'zero active/waiting/unread agents keeps Topbar/Sidebar beads completely hidden',
    (before, after) =>
      all(
        before.event.is('agentCountsChanged'),
        before.runningCount.eq(0),
        before.blockedCount.eq(0),
        before.unreadDoneCount.eq(0),
      ).implies(not(after.beadsVisible)),
  ),
]

// Broken variant A: tieBreaker overwrites userPicked selection (must be refuted!).
const brokenTieBreakerStealsSelection = orbitRouterRule.step(({ event, pickedRow, rerankedTopRow, selectedRow, userPicked, confidentPick, dotVisible, beadsVisible }) => ({
  selectedRow: when(event.is('tieBreakerArrived'), rerankedTopRow, when(event.is('userPickRow'), pickedRow, selectedRow)), // BUG: ignores userPicked!
  userPicked: any(event.is('userPickRow'), userPicked),
  confidentPick,
  lastClickCommitted: all(event.is('clickRow'), not(event.is('clickRow'))),
  dotVisible,
  aiStartedFromDot: all(event.is('clickRow'), not(event.is('clickRow'))),
  beadsVisible,
}))

// Broken variant B: highlightText immediately starts AI (must be refuted!).
const brokenHighlightStartsAI = orbitRouterRule.step(({ event, selectedRow, userPicked, confidentPick, beadsVisible }) => ({
  selectedRow,
  userPicked,
  confidentPick,
  lastClickCommitted: all(event.is('clickRow'), not(event.is('clickRow'))),
  dotVisible: event.is('highlightText'),
  aiStartedFromDot: event.is('highlightText'), // BUG: highlight triggers AI immediately!
  beadsVisible,
}))

const verdict = proveSteps(orbitRouterRule, [], stepLaws)
if (!verdict.proven || !verdict.checked) {
  console.error('OrbitRouterAndDotPolicy proof failed:', verdict)
  process.exit(1)
}

const refA = proveSteps(brokenTieBreakerStealsSelection, [], [stepLaws[0]])
if (refA.proven) {
  console.error('Expected BrokenTieBreakerStealsSelection to be refuted!')
  process.exit(1)
}

const refB = proveSteps(brokenHighlightStartsAI, [], [stepLaws[3]])
if (refB.proven) {
  console.error('Expected BrokenHighlightStartsAI to be refuted!')
  process.exit(1)
}

console.log(
  'ORBIT ROUTER & DOT POLICY PROOF: PROVEN & KERNEL-CHECKED (5 step laws, 2 broken variants refuted)',
)
