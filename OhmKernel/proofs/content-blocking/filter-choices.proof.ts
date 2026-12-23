// Kernel-checked laws of what the person chooses for ad blocking, with the bugs they rule out.
//
// Scope: gdp-wired proves laws of this TypeScript rule, not of the C# it describes. It is written step for step from
// ContentBlockingLedger.ChooseFilterList, SetScope, SetUpdates, ResetFilterLists, SetBlocksContent and SetBlocking,
// FilterLibrary.Switched and IsOn, and Device.Blocks (OhmKernel/src/OhmKernel/Application), so a law proven here holds
// for every order of the modeled events; that the code takes those steps is what SiteContentBlockingTests checks.
//
// The rule follows one catalog list and one site, whichever they are: `startsOn` says how the list starts on this
// device, and `recommended` whether its kind's switch turns it on. The store keeps `chosen` and, with it, `value`, and
// `tuned`, that the list applies on some websites alone or does not update; `isOn`, `customized` and `blocks` are what
// the settings and a page derive. Every list goes through the same steps apart from the others, so what holds for one
// holds for all, and the settings say "customized" when any list is.
//
// Run: NODE_PATH=~/.bun/install/global/node_modules bun run OhmKernel/proofs/content-blocking/filter-choices.proof.ts
// Exits 0 only when every law is proven and kernel-checked, no run of the shipping rule breaks one, and every mutant is
// refused at its law and broken by a concrete run from the start.

import {bool, oneOf, proveSteps, rule, type Verdict} from 'gdp-wired'

const rows: {claim: string, ok: boolean, detail: string}[] = []
const events = [
  'blockingOn', 'blockingOff', 'listOn', 'listOff', 'kindOn', 'kindOff', 'tune', 'untune', 'reset', 'pause', 'resume',
] as const

type Bugs = {
  keepsEveryChoice?: boolean, kindTurnsOnAll?: boolean, offForgetsLists?: boolean, pauseTurnsOff?: boolean,
  resetSkips?: boolean, resetKeepsTuning?: boolean,
}

const choices = (name: string, bug: Bugs = {}) => rule(name)
  .inputs({ev: oneOf(...events), startsOn: bool, recommended: bool})
  // How the list starts never changes while Ohm runs: the first step takes it, and the rest keep it.
  .state({
    known: bool.from(false), starts: bool.from(false), isRecommended: bool.from(false),
    chosen: bool.from(false), value: bool.from(false), tuned: bool.from(false), blocking: bool.from(true), paused: bool.from(false),
    isOn: bool.from(false), customized: bool.from(false), blocks: bool.from(true),
  })
  .step(({ev, startsOn, recommended, known, starts, isRecommended, chosen, value, tuned, blocking, paused}) => {
    const start = known.and(starts).or(known.not().and(startsOn))
    const advised = known.and(isRecommended).or(known.not().and(recommended))
    const sets = ev.is('listOn').or(ev.is('listOff')).or(ev.is('kindOn')).or(ev.is('kindOff'))
    const to = ev.is('listOn').or(ev.is('kindOn').and(bug.kindTurnsOnAll ? ev.is('kindOn') : advised))
    const differs = to.and(start.not()).or(to.not().and(start))
    const forgets = ev.is('reset').and(bug.resetSkips ? value : ev.is('reset'))
      .or(bug.offForgetsLists ? ev.is('blockingOff') : ev.is('reset').and(ev.is('pause')))
    const chosen2 = sets.and(bug.keepsEveryChoice ? sets : differs).or(sets.not().and(chosen).and(forgets.not()))
    const value2 = sets.and(to).or(sets.not().and(value))
    const tuned2 = ev.is('tune').or(tuned.and(ev.is('untune').not())
      .and(bug.resetKeepsTuning ? ev.is('untune').not() : ev.is('reset').not()))
    const blocking2 = ev.is('blockingOn').or(blocking.and(ev.is('blockingOff').not())
      .and(bug.pauseTurnsOff ? ev.is('pause').not() : ev.is('blockingOff').not()))
    const paused2 = ev.is('pause').or(paused.and(ev.is('resume').not()))
    return {
      known: known.or(known.not()), starts: start, isRecommended: advised, chosen: chosen2, value: value2, tuned: tuned2,
      blocking: blocking2, paused: paused2,
      isOn: chosen2.and(value2).or(chosen2.not().and(start)),
      customized: chosen2.or(tuned2),
      blocks: blocking2.and(paused2.not()),
    }
  })

type Choices = ReturnType<typeof choices>
const iff = (a: any, b: any) => a.and(b).or(a.not().and(b.not()))
const laws = (r: Choices) => ({
  customized: r.law('a list is customized exactly when it is not as it starts',
    ({known, customized, tuned, isOn, starts}) => known.implies(iff(customized, tuned.or(iff(isOn, starts).not())))),
  blocks: r.law('a page blocks exactly while blocking is on and its site is not paused',
    ({blocks, blocking, paused}) => iff(blocks, blocking.and(paused.not()))),
})
const steps = (r: Choices) => ({
  listOn: r.stepLaw('turning a list on turns it on', (_, after) => after.isOn, ({ev}) => ev.is('listOn')),
  listOff: r.stepLaw('turning a list off turns it off', (_, after) => after.isOn.not(), ({ev}) => ev.is('listOff')),
  kindOn: r.stepLaw("a kind's switch turns on its recommended lists alone", (_, after) => iff(after.isOn, after.isRecommended),
    ({ev}) => ev.is('kindOn')),
  kindOff: r.stepLaw("a kind's switch turns every list of it off", (_, after) => after.isOn.not(), ({ev}) => ev.is('kindOff')),
  reset: r.stepLaw('restoring the defaults leaves nothing customized', (_, after) => after.customized.not(), ({ev}) => ev.is('reset')),
  kept: r.stepLaw('turning blocking on or off, or pausing a site, leaves the lists as they are',
    (before, after) => iff(after.chosen, before.chosen).and(iff(after.value, before.value)).and(iff(after.tuned, before.tuned)),
    ({ev}) => ev.is('blockingOn').or(ev.is('blockingOff')).or(ev.is('pause')).or(ev.is('resume'))),
  site: r.stepLaw('pausing a site leaves blocking on everywhere else, and lists never pause one',
    (before, after) => iff(after.blocking, before.blocking), ({ev}) => ev.is('blockingOn').or(ev.is('blockingOff')).not()),
  resumed: r.stepLaw('a site resumed blocks again whenever blocking is on', (_, after) => iff(after.blocks, after.blocking),
    ({ev}) => ev.is('resume')),
})

// The shortest run from the start whose last step `breaks`, judged on decoded states apart from the prover.
type St = Record<string, unknown>
type Breaks = (before: St, request: St, after: St) => boolean
const requests: St[] = events.flatMap(ev => [false, true].flatMap(startsOn => [false, true].map(recommended => ({ev, startsOn, recommended}))))
const shortestRun = (r: Choices, breaks: Breaks): string[] | undefined => {
  const any = r as any
  const m = any.compiled(), p = any.encodeParams({})
  let frontier: [unknown, string[]][] = [[m.init(p), []]]
  const seen = new Set([JSON.stringify(any.decode(frontier[0][0]))])
  while (frontier.length > 0) {
    const next: typeof frontier = []
    for (const [state, trace] of frontier) for (const request of requests) {
      const after = m.step(p, structuredClone(state), any.encodeInput(request))
      const decoded = any.decode(after) as St
      const step = [request.ev, request.startsOn ? 'startsOn' : '', request.recommended ? 'recommended' : ''].filter(Boolean).join('+')
      if (breaks(any.decode(state) as St, request, decoded)) return [...trace, step]
      const key = JSON.stringify(decoded)
      if (!seen.has(key)) { seen.add(key); next.push([after, [...trace, step]]) }
    }
    frontier = next
  }
}
const breaks: Record<string, Breaks> = {
  customized: (_, __, s) => s.known === true && s.customized !== (s.tuned === true || s.isOn !== s.starts),
  blocks: (_, __, s) => s.blocks !== (s.blocking === true && !s.paused),
  listOn: (_, q, s) => q.ev === 'listOn' && !s.isOn,
  listOff: (_, q, s) => q.ev === 'listOff' && s.isOn === true,
  kindOn: (_, q, s) => q.ev === 'kindOn' && s.isOn !== s.isRecommended,
  kindOff: (_, q, s) => q.ev === 'kindOff' && s.isOn === true,
  reset: (_, q, s) => q.ev === 'reset' && s.customized === true,
  kept: (b, q, s) => ['blockingOn', 'blockingOff', 'pause', 'resume'].includes(q.ev as string)
    && (b.chosen !== s.chosen || b.value !== s.value || b.tuned !== s.tuned),
  site: (b, q, s) => q.ev !== 'blockingOn' && q.ev !== 'blockingOff' && b.blocking !== s.blocking,
  resumed: (_, q, s) => q.ev === 'resume' && s.blocks !== s.blocking,
}

const shipped = choices('FilterChoices')
const verdict: Verdict = proveSteps(shipped, Object.values(laws(shipped)), Object.values(steps(shipped)))
const names = [...Object.values(laws(shipped)), ...Object.values(steps(shipped))].map((law: {name: string}) => law.name)
rows.push({claim: `FilterChoices: ${names.length} laws`, ok: verdict.proven === true && verdict.checked === true,
  detail: names.join('; ') + (verdict.proven ? '' : ` | goal ${verdict.goal}`)})
for (const [law, broken] of Object.entries(breaks)) {
  const run = shortestRun(shipped, broken)
  rows.push({claim: `no run of the shipping rule breaks '${law}'`, ok: run == null, detail: run?.join(' > ') ?? 'every state searched'})
}

const mutants: [string, Bugs, string][] = [
  ['keeps a choice that is how the list starts', {keepsEveryChoice: true}, 'customized'],
  ["a kind's switch turns on every list of it", {kindTurnsOnAll: true}, 'kindOn'],
  ['turning blocking off forgets the lists', {offForgetsLists: true}, 'kept'],
  ['pausing a site turns blocking off', {pauseTurnsOff: true}, 'site'],
  ['restoring the defaults skips a list turned off', {resetSkips: true}, 'reset'],
  ["restoring the defaults leaves a list's websites", {resetKeepsTuning: true}, 'reset'],
]
for (const [name, bug, target] of mutants) {
  const m = choices(name, bug)
  const law = (laws(m) as any)[target], step = (steps(m) as any)[target]
  const refused: Verdict = proveSteps(m, law ? [law] : [], step ? [step] : [])
  const run = shortestRun(m, breaks[target])
  rows.push({claim: `mutant ${name}`, ok: refused.proven === false && run != null, detail: `refused at '${refused.goal}'; run: ${run?.join(' > ')}`})
}

for (const row of rows) console.log(`${row.ok ? 'PASS' : 'FAIL'}  ${row.claim}\n      ${row.detail}`)
const failed = rows.filter(row => !row.ok).length
console.log(failed === 0 ? `\nAll ${rows.length} checks passed.` : `\n${failed} of ${rows.length} checks FAILED.`)
process.exit(failed === 0 ? 0 : 1)
