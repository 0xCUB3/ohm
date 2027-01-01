// Kernel-checked laws of taking a site's sign-in along as a page moves between engines, with the bugs they rule out.
//
// Scope: gdp-wired proves laws of these TypeScript rules, not of the C# they describe. Each is written step for step
// from SignInCarries.cs, Pages.Enter/Create and Page.AwaitsCreation (OhmKernel/src/OhmKernel/Application/Pages), so a
// law proven here holds for every order of the modeled events; that the code takes those steps is what
// SignInCarryTests and CrossEngineHistoryWalkTests check. Which cookies an engine reads for a site is each engine's
// own code, which no law here covers.
//
// Model 1: one page's carry. `begin` is Pages.Enter for a live page, or Pages.OpensWithSignIn for one that just opened,
// which takes the same steps: SignInCarries.Begin reads both engines unless
// MayCarry refuses (a private page, a locked Space, data being cleared), and the page waits (AwaitsCreation) or its
// engine creates it at once. `left` and `entered` are the engines' answers (SignInCarries.Read), and the later of them
// writes when the page still waits, MayCarry still holds and there is something to take (`some`), or else creates the
// page. `written` is SignInCarries.Written. `clear` is DataDeletionIntent.Route: Abandon, then the erasures, which
// `cleared` ends. An answer to an abandoned carry finds nothing waiting. `close` is ReleasePage.
// Model 2: SignInCarries.Replaces. `leftOnly` and `enteredOnly` say SignInSite.SignIns finds an engine a sign-in beside
// the other; `outlasts` is SignInSite.Outlasts; `entered` that the engine the page enters keeps any cookie of the site.
//
// Run: NODE_PATH=~/.bun/install/global/node_modules bun run OhmKernel/proofs/pages/sign-in-carry.proof.ts
// Exits 0 only when every law is proven and kernel-checked, and every mutant is refused at its law and broken by a
// concrete run from the start.

import {bool, nat, oneOf, proveSteps, rule, when, type Verdict} from 'gdp-wired'

const rows: {claim: string, ok: boolean, detail: string}[] = []

// MARK: - Model 1: a page's carry

type Bugs = {trustsFirstCheck?: boolean, clearLeavesCarry?: boolean, closedPageOpens?: boolean, nothingToTakeWaits?: boolean,
  privateReads?: boolean}

const carry = (name: string, bug: Bugs = {}) => rule(name)
  .inputs({ev: oneOf('begin', 'left', 'entered', 'written', 'lock', 'unlock', 'clear', 'cleared', 'close'), some: bool, hidden: bool})
  .state({
    page: oneOf('live', 'waiting', 'created', 'closed').from('live'),
    // The carry waits for each engine's answer, or for the write.
    awaitsLeft: bool.from(false), awaitsEntered: bool.from(false), awaitsWrite: bool.from(false),
    isPrivate: bool.from(false), locked: bool.from(false), clearing: bool.from(false),
    creations: nat.from(0),
    // What this step asked of the engines, and whether it was allowed to.
    reads: bool.from(false), writes: bool.from(false), allowed: bool.from(true),
  })
  .flags(({ev, some, hidden, page, awaitsLeft, awaitsEntered, awaitsWrite, isPrivate, locked, clearing}) => {
    const begins = ev.is('begin').and(page.is('live'))
    const mayRead = (bug.privateReads ? hidden.or(hidden.not()) : hidden.not()).and(locked.not()).and(clearing.not())
    const mayWrite = bug.trustsFirstCheck ? isPrivate.or(isPrivate.not()) : isPrivate.not().and(locked.not()).and(clearing.not())
    const answersLeft = ev.is('left').and(awaitsLeft)
    const answersEntered = ev.is('entered').and(awaitsEntered)
    const both = answersLeft.and(awaitsEntered.not()).or(answersEntered.and(awaitsLeft.not()))
    const waits = bug.closedPageOpens ? page.is('waiting').or(page.is('closed')) : page.is('waiting')
    const writesNow = both.and(waits).and(mayWrite).and(some)
    const abandons = ev.is('clear').and(bug.clearLeavesCarry ? some.and(some.not()) : awaitsLeft.or(awaitsEntered).or(awaitsWrite))
    const finishes = (bug.nothingToTakeWaits ? both.and(waits).and(mayWrite.not()) : both.and(writesNow.not()))
      .or(ev.is('written').and(awaitsWrite)).or(abandons)
    return {begins, mayRead, mayWrite, answersLeft, answersEntered, writesNow, abandons,
      creates: begins.and(mayRead.not()).or(finishes.and(waits))}
  })
  .step(({ev, hidden, page, awaitsLeft, awaitsEntered, awaitsWrite, isPrivate, locked, clearing, creations, begins, mayRead,
    answersLeft, answersEntered, writesNow, abandons, creates}) => ({
    page: when(creates, 'created', when(begins, 'waiting', when(ev.is('close'), 'closed', page))),
    awaitsLeft: abandons.not().and(begins.and(mayRead).or(begins.not().and(awaitsLeft).and(answersLeft.not()))),
    awaitsEntered: abandons.not().and(begins.and(mayRead).or(begins.not().and(awaitsEntered).and(answersEntered.not()))),
    awaitsWrite: abandons.not().and(writesNow.or(awaitsWrite.and(ev.is('written').not()))),
    isPrivate: begins.and(hidden).or(begins.not().and(isPrivate)),
    locked: ev.is('lock').or(locked.and(ev.is('unlock').not())),
    clearing: ev.is('clear').or(clearing.and(ev.is('cleared').not())),
    creations: when(creates, creations.plus(1), creations),
    reads: begins.and(mayRead),
    writes: writesNow,
    // The rule itself, restated apart from the flags the bugs change.
    allowed: begins.and(hidden).or(begins.not().and(isPrivate)).not().and(locked.not()).and(clearing.not()),
  }))

const shipped = carry('SignInCarries')
type Carry = typeof shipped
const carryLaws = (r: Carry) => ({
  allowed: r.law('cookies are read or written only for a page that is not private, in a profile not locked nor being cleared',
    ({reads, writes, allowed}) => reads.or(writes).implies(allowed)),
  once: r.law('a page is created at most once, and not while it still waits',
    ({page, creations}) => creations.atMost(1).and(page.is('live').or(page.is('waiting')).implies(creations.eq(0)))),
  opens: r.law('a page that waits has an answer coming that opens it',
    ({page, awaitsLeft, awaitsEntered, awaitsWrite}) => page.is('waiting').implies(awaitsLeft.or(awaitsEntered).or(awaitsWrite))),
  order: r.law('a write waits for both answers, and the page for the write',
    ({awaitsLeft, awaitsEntered, awaitsWrite, page}) =>
      awaitsWrite.implies(awaitsLeft.not().and(awaitsEntered.not()).and(page.is('created').not()))),
})
const carrySteps = (r: Carry) => ({
  cleared: r.stepLaw('clearing data leaves no carry that could bring it back',
    (_, after) => after.awaitsLeft.not().and(after.awaitsEntered.not()).and(after.awaitsWrite.not()), ({ev}) => ev.is('clear')),
  closed: r.stepLaw('a page that closed is never created', (_, after) => after.page.is('created').not(), ({page}) => page.is('closed')),
})

// MARK: - Model 2: which engine's cookies win

const choice = (name: string, bug: {leftAlwaysWins?: boolean} = {}) => rule(name)
  .inputs({leftOnly: bool, enteredOnly: bool, entered: bool, leavesSite: bool, outlasts: bool})
  .state({replaces: bool.from(false)})
  .step(({leftOnly, enteredOnly, entered, leavesSite, outlasts}) => ({
    replaces: bug.leftAlwaysWins ? leavesSite.or(entered.not())
      : leavesSite.and(enteredOnly.and(leftOnly.not()).not())
        .or(leavesSite.not().and(entered.not().or(leftOnly.and(enteredOnly.not().or(outlasts))))),
  }))
type Choice = ReturnType<typeof choice>
const choiceSteps = (r: Choice) => ({
  kept: r.stepLaw('a sign-in only the engine the page enters has is never replaced', (_, after) => after.replaces.not(),
    ({leftOnly, enteredOnly, entered}) => enteredOnly.and(leftOnly.not()).and(entered)),
  taken: r.stepLaw('a sign-in only the engine the page leaves has is always taken', (_, after) => after.replaces,
    ({leftOnly, enteredOnly}) => leftOnly.and(enteredOnly.not())),
  used: r.stepLaw('between two sign-ins, the engine the site was used in wins', (_, after) => after.replaces,
    ({leftOnly, enteredOnly, leavesSite}) => leavesSite.and(leftOnly.or(enteredOnly.not()))),
})

// MARK: - Checks

const prove = (name: string, verdict: Verdict, laws: string[]) => rows.push({claim: `${name}: ${laws.length} laws`,
  ok: verdict.proven === true && verdict.checked === true, detail: laws.join('; ') + (verdict.proven ? '' : ` | goal ${verdict.goal}`)})

// The shortest run from the start whose last step `breaks`, judged on decoded states apart from the prover.
type St = Record<string, unknown>
type Breaks = (before: St, request: St, after: St) => boolean
const shortestRun = (r: Carry | Choice, requests: St[], breaks: Breaks): string[] | undefined => {
  const any = r as Carry
  const m = any.compiled()
  const p = any.encodeParams({} as never)
  const show = (request: St) => Object.entries(request).filter(([, value]) => value !== false)
    .map(([key, value]) => value === true ? key : value).join('+')
  let frontier: [unknown, string[]][] = [[m.init(p), []]]
  const seen = new Set([JSON.stringify(any.decode(frontier[0][0] as never))])
  while (frontier.length > 0) {
    const next: typeof frontier = []
    for (const [state, trace] of frontier) for (const request of requests) {
      const after = m.step(p, structuredClone(state) as never, any.encodeInput(request as never))
      const decoded = any.decode(after as never) as St
      if ((decoded.creations as number ?? 0) > 2) continue
      if (breaks(any.decode(state as never) as St, request, decoded)) return [...trace, show(request)]
      const key = JSON.stringify(decoded)
      if (!seen.has(key)) { seen.add(key); next.push([after, [...trace, show(request)]]) }
    }
    frontier = next
  }
}
const both = [false, true]
const carryRequests: St[] = ['begin', 'left', 'entered', 'written', 'lock', 'unlock', 'clear', 'cleared', 'close']
  .flatMap(ev => both.flatMap(some => both.map(hidden => ({ev, some, hidden}))))
const choiceRequests: St[] = both.flatMap(leftOnly => both.flatMap(enteredOnly => both.flatMap(entered => both.flatMap(leavesSite =>
  both.map(outlasts => ({leftOnly, enteredOnly, entered, leavesSite, outlasts}))))))
const carryBreaks = {
  allowed: (_: St, __: St, s: St) => (s.reads || s.writes) === true && !s.allowed,
  opens: (_: St, __: St, s: St) => s.page === 'waiting' && !s.awaitsLeft && !s.awaitsEntered && !s.awaitsWrite,
  once: (_: St, __: St, s: St) => (s.creations as number) > 1 || (s.page === 'waiting' && s.creations !== 0),
  cleared: (_: St, q: St, s: St) => q.ev === 'clear' && (s.awaitsLeft || s.awaitsEntered || s.awaitsWrite) === true,
  closed: (b: St, _: St, s: St) => b.page === 'closed' && s.page === 'created',
}
const keptBreaks: Breaks = (_, q, s) => q.enteredOnly === true && !q.leftOnly && q.entered === true && s.replaces === true

const refute = (name: string, target: string, verdict: Verdict, run: string[] | undefined) =>
  rows.push({claim: `mutant ${name}`, ok: verdict.proven === false && verdict.goal?.startsWith(target) === true && run != null,
    detail: `refused at '${verdict.goal}'; run: ${run?.join(' > ')}`})
const names = (laws: object) => Object.values(laws).map((law: {name: string}) => law.name)

prove('SignInCarries', proveSteps(shipped, Object.values(carryLaws(shipped)), Object.values(carrySteps(shipped))),
  [...names(carryLaws(shipped)), ...names(carrySteps(shipped))])
const replaces = choice('Replaces')
prove('Replaces', proveSteps(replaces, [], Object.values(choiceSteps(replaces))), names(choiceSteps(replaces)))

for (const [law, breaks] of Object.entries(carryBreaks)) {
  const run = shortestRun(shipped, carryRequests, breaks)
  rows.push({claim: `no run of the shipping carry breaks '${law}'`, ok: run == null, detail: run?.join(' > ') ?? 'every state searched'})
}

const mutants: [string, Bugs, keyof typeof carryBreaks][] = [
  ['writes after the Space locked', {trustsFirstCheck: true}, 'allowed'],
  ['reads for a private page', {privateReads: true}, 'allowed'],
  ['waits when there is nothing to take', {nothingToTakeWaits: true}, 'opens'],
  ['creates a page that closed', {closedPageOpens: true}, 'closed'],
  ['clearing leaves the carry', {clearLeavesCarry: true}, 'cleared'],
]
for (const [name, bug, target] of mutants) {
  const m = carry(name, bug)
  const laws = Object.values(carryLaws(m))
  const run = shortestRun(m, carryRequests, carryBreaks[target])
  if (target === 'closed' || target === 'cleared') {
    const step = carrySteps(m)[target]
    refute(name, step.name, proveSteps(m, laws, [step]), run)
  } else refute(name, carryLaws(m)[target].name, proveSteps(m, laws, []), run)
}
const leftWins = choice('the engine left always wins', {leftAlwaysWins: true})
refute('the engine left always wins', choiceSteps(leftWins).kept.name, proveSteps(leftWins, [], [choiceSteps(leftWins).kept]),
  shortestRun(leftWins, choiceRequests, keptBreaks))

for (const row of rows) console.log(`${row.ok ? 'PASS' : 'FAIL'}  ${row.claim}\n      ${row.detail}`)
const failed = rows.filter(row => !row.ok).length
console.log(failed === 0 ? `\nAll ${rows.length} checks passed.` : `\n${failed} of ${rows.length} checks FAILED.`)
process.exit(failed === 0 ? 0 : 1)
