// Kernel-checked laws of the one extension list and the engines that follow it, with the bugs they rule out.
//
// Scope: gdp-wired proves laws of this TypeScript rule, not of the C# it describes. The rule is written step for step
// from ExtensionLibrary.cs, LibraryExtension.cs, ExtensionRequests.cs and Extensions.cs (Hearing, Missing, Changed,
// Follow, CatchUp, Renew), for one extension and one engine that may be asleep. Extensions do not affect each other,
// except that several missing from one report are lost ones, which `alone` says. That the code takes these steps is
// what ExtensionLibraryTests check on the compiled core.
//
// - `listed`, `on`, `only` are the list's: whether the person has the extension, whether it is on, and whether it is
//   kept to the sites they allowed. `kept`, `removing`, `refused`, `knownOn` and `knownOnly` are the engine's place: what it last said.
// - `runs` says the engine has a page of the profile, `heard` that it reported since. `asked…` are ExtensionRequests.
// - `has`, `isOn`, `isOnly` are the engine's own copy, which commands, its own page and accidents change.
// - `cmd…` are commands on their way. `report…` is a report on its way, a picture of the copy when it was made, so an
//   answer to an older request can arrive after a newer choice. A request asked again before the first ran is one.
//
// Run: NODE_PATH=<folder holding gdp-wired> bun run OhmKernel/proofs/extensions/extension-library.proof.ts
// Exits 0 only when every law is proven and kernel-checked and every mutant is refused.

import {bool, oneOf, proveSteps, rule, when} from 'gdp-wired'

const events = ['turnOn', 'turnOff', 'allowAll', 'allowSome', 'remove', 'add', 'pageOpens', 'pageCloses', 'engineWorks',
  'engineReports', 'hear', 'ownPageOn', 'ownPageOff', 'ownPageRemoves', 'copyLost'] as const

type Bugs = {
  /** A report always wins, as a plain mirror of the engine would. */
  followsEcho?: boolean,
  /** A removed extension is taken back from an engine that has not removed it yet. */
  takesBack?: boolean,
  /** A copy missing from the first report counts as removed by the person. */
  losesLost?: boolean,
  /** Changes are sent to an engine that has no page of the profile. */
  wakesEngine?: boolean,
  /** An engine gets every site, whatever the person allowed. */
  installsWithAll?: boolean,
}

const library = (bug: Bugs = {}) => rule('extension library')
  .inputs({ev: oneOf(...events), alone: bool, runsIt: bool})
  .state({
    listed: bool.from(false), on: bool.from(true), only: bool.from(false),
    kept: bool.from(false), removing: bool.from(false), refused: bool.from(false),
    knownOn: bool.from(false), knownOnly: bool.from(false),
    runs: bool.from(false), heard: bool.from(false),
    askedOn: bool.from(false), askedOnly: bool.from(false), askedRemoval: bool.from(false), askedInstall: bool.from(false),
    has: bool.from(false), isOn: bool.from(false), isOnly: bool.from(false),
    cmdOn: bool.from(false), cmdOnTo: bool.from(false), cmdOnly: bool.from(false), cmdOnlyTo: bool.from(false),
    cmdRemove: bool.from(false), cmdInstall: bool.from(false), cmdInstallOnly: bool.from(false),
    report: bool.from(false), reportHas: bool.from(false), reportOn: bool.from(false), reportOnly: bool.from(false),
  })
  .flags(({ev, alone, listed, on, only, kept, removing, refused, knownOn, knownOnly, runs, heard, askedOn, askedOnly, askedInstall, askedRemoval,
    report, reportHas, reportOn, reportOnly}) => {
    const hear = ev.is('hear').and(report)
    const isFirst = hear.and(runs.and(heard).not())
    // LibraryExtension.Hearing. A copy waiting to be removed changes nothing.
    const says = hear.and(reportHas).and(bug.takesBack ? hear : removing.not())
    const adopts = says.and(listed.not())
    const meets = says.and(listed).and(kept.not())
    const answers = says.and(listed).and(kept)
    // ExtensionRequests.Settles: the engine says something new, and whether the core had asked.
    const newOn = answers.and(reportOn.iff(knownOn).not())
    const newOnly = answers.and(reportOnly.iff(knownOnly).not())
    const followsOn = bug.followsEcho ? answers : newOn.and(askedOn.not())
    const followsOnly = bug.followsEcho ? answers : newOnly.and(askedOnly.not())
    // LibraryExtension.Missing.
    const missing = hear.and(reportHas.not())
    const removedThere = missing.and(kept).and(alone).and(bug.losesLost ? missing : isFirst.not())
    const removes = ev.is('remove').and(listed)
    const adds = ev.is('add').and(listed.not())
    const toOn = ev.is('turnOn').and(listed), toOff = ev.is('turnOff').and(listed)
    const toAll = ev.is('allowAll').and(listed), toSome = ev.is('allowSome').and(listed)
    // The list and the place after the step.
    const listedNext = listed.and(removes.not()).and(removedThere.not()).or(adopts).or(adds)
    const onNext = when(adopts.or(followsOn), reportOn, toOn.or(adds).or(on.and(toOff.not())))
    // ExtensionSiteAccess.Met: two copies that were both there keep the narrower access; one the core installed has its own.
    const onlyNext = when(adopts.or(followsOnly), reportOnly,
      when(meets.and(askedInstall.not()), only.or(reportOnly), toSome.or(only.and(toAll.not()).and(adds.not()))))
    const keptNext = kept.and(removes.not()).and(missing.not()).or(says)
    const removingNext = removing.and(missing.not()).and(says.not()).or(removes.and(kept))
    const refusedNext = refused.and(removes.not()).and(says.not())
    const knownOnNext = when(says, reportOn, knownOn), knownOnlyNext = when(says, reportOnly, knownOnly)
    // Follow: a page opens or the last one goes.
    const opens = ev.is('pageOpens').and(runs.not()), closes = ev.is('pageCloses').and(runs)
    const runsNext = runs.and(closes.not()).or(opens)
    const heardNext = heard.and(closes.not()).or(hear.and(runs))
    // ExtensionRequests after what was heard, and Renew once the person chose.
    const chose = toOn.or(toOff).or(toAll).or(toSome)
    const keepsOn = askedOn.and(newOn.not()).and(chose.and(onNext.iff(knownOn).not()).not()).and(closes.not())
    const keepsOnly = askedOnly.and(newOnly.not()).and(chose.and(onlyNext.iff(knownOnly).not()).not()).and(closes.not())
    const keepsInstall = askedInstall.and(says.not()).and(closes.not())
    const keepsRemoval = askedRemoval.and(removingNext).and(closes.not())
    // CatchUp, for an engine that runs the profile and said what it keeps.
    const catches = bug.wakesEngine ? listed.or(listed.not()) : runsNext.and(heardNext)
    const asksOnly = catches.and(keptNext).and(listedNext).and(onlyNext.iff(knownOnlyNext).not()).and(keepsOnly.not())
    const asksOn = catches.and(keptNext).and(listedNext).and(onNext.iff(knownOnNext).not()).and(keepsOn.not())
    const asksRemoval = catches.and(removingNext).and(keepsRemoval.not())
    const asksInstall = catches.and(listedNext).and(onNext).and(keptNext.or(removingNext).or(refusedNext).not()).and(keepsInstall.not())
    return {hear, isFirst, says, adopts, answers, newOn, newOnly, missing, removedThere, listedNext, onNext, onlyNext, keptNext,
      removingNext, refusedNext, knownOnNext, knownOnlyNext, runsNext, heardNext, keepsOn, keepsOnly, keepsInstall, keepsRemoval,
      asksOnly, asksOn, asksRemoval, asksInstall}
  })
  .step(({ev, runsIt, runs, has, isOn, isOnly, cmdOn, cmdOnTo, cmdOnly, cmdOnlyTo,
    cmdRemove, cmdInstall, cmdInstallOnly, report, reportHas, reportOn, reportOnly,
    hear, listedNext, onNext, onlyNext, keptNext, removingNext, refusedNext, knownOnNext, knownOnlyNext, runsNext, heardNext,
    keepsOn, keepsOnly, keepsInstall, keepsRemoval, asksOnly, asksOn, asksRemoval, asksInstall}) => {
    // The engine runs what it was asked, in order: site access, then on or off, then the removal or the install.
    const works = ev.is('engineWorks')
    const installs = works.and(cmdInstall).and(runsIt)
    const alive = has.and(works.and(cmdRemove).not())
    const own = runs.and(has)
    const reports = ev.is('engineReports')
    return {
      listed: listedNext, on: onNext, only: onlyNext,
      kept: keptNext, removing: removingNext,
      refused: refusedNext.or(works.and(cmdInstall).and(runsIt.not()).and(keptNext.or(removingNext).not())).and(listedNext),
      knownOn: knownOnNext, knownOnly: knownOnlyNext, runs: runsNext, heard: heardNext,
      askedOn: keepsOn.or(asksOn), askedOnly: keepsOnly.or(asksOnly), askedRemoval: keepsRemoval.or(asksRemoval),
      askedInstall: keepsInstall.or(asksInstall),
      has: installs.or(alive.and(ev.is('ownPageRemoves').and(own).not()).and(ev.is('copyLost').and(runs.not()).not())),
      isOn: when(installs, installs, when(works.and(has).and(cmdOn), cmdOnTo,
        when(ev.is('ownPageOn').and(own), has, isOn.and(ev.is('ownPageOff').and(own).not())))),
      isOnly: when(installs, cmdInstallOnly, when(works.and(has).and(cmdOnly), cmdOnlyTo, isOnly)),
      cmdOnly: asksOnly.or(cmdOnly.and(works.not())), cmdOnlyTo: when(asksOnly, onlyNext, cmdOnlyTo),
      cmdOn: asksOn.or(cmdOn.and(works.not())), cmdOnTo: when(asksOn, onNext, cmdOnTo),
      cmdRemove: asksRemoval.or(cmdRemove.and(works.not())),
      cmdInstall: asksInstall.or(cmdInstall.and(works.not())),
      cmdInstallOnly: when(asksInstall, bug.installsWithAll ? onlyNext.and(onlyNext.not()) : onlyNext, cmdInstallOnly),
      report: reports.or(report.and(hear.not())),
      reportHas: when(reports, has, reportHas), reportOn: when(reports, isOn, reportOn), reportOnly: when(reports, isOnly, reportOnly),
    }
  })

const laws = (r: ReturnType<typeof library>) => [
  r.law('once a running engine has reported and nothing is asked, what it said of a kept copy is what the person chose',
    ({listed, heard, runs, kept, askedOn, askedOnly, on, only, knownOn, knownOnly}) =>
      listed.and(heard).and(runs).and(kept).implies(
        askedOn.or(on.iff(knownOn)).and(askedOnly.or(only.iff(knownOnly))))),
  r.law('a copy the engine still has to remove is asked to go once it runs and has reported',
    ({heard, runs, removing, askedRemoval}) => heard.and(runs).and(removing).implies(askedRemoval)),
  r.law('an extension that is on has a copy, was refused, or is asked for, in an engine that runs and has reported',
    ({listed, on, heard, runs, kept, removing, refused, askedInstall}) =>
      listed.and(on).and(heard).and(runs).and(kept.or(removing).or(refused).not()).implies(askedInstall)),
  r.law('an extension has one place in an engine', ({kept, removing, refused}) =>
    kept.and(removing).not().and(kept.and(refused).not()).and(removing.and(refused).not())),
  r.law('an engine has reported only while it runs', ({heard, runs}) => heard.implies(runs)),
]

const steps = (r: ReturnType<typeof library>) => [
  r.stepLaw('a report never brings back an extension the person removed',
    (_, after) => after.listed.not(), ({hear, listed, removing}) => hear.and(listed.not()).and(removing)),
  r.stepLaw('a copy missing from the first report since the engine ran is lost, never the person\'s removal',
    (_, after) => after.listed, ({isFirst, missing, listed}) => isFirst.and(missing).and(listed)),
  r.stepLaw('only the person, or a copy gone from a running engine\'s own page, takes an extension off the list',
    (_, after) => after.listed, ({ev, listed, removedThere}) => listed.and(ev.is('remove').not()).and(removedThere.not())),
  r.stepLaw('a report that repeats the engine\'s last word changes no choice',
    ({on, only}, after) => after.on.iff(on).and(after.only.iff(only)),
    ({answers, reportOn, reportOnly, knownOn, knownOnly}) =>
      answers.and(reportOn.iff(knownOn)).and(reportOnly.iff(knownOnly))),
  r.stepLaw('nothing new is asked of an engine with no page of the profile',
    ({cmdRemove, askedOn, askedOnly, askedInstall}, after) => after.askedOn.implies(askedOn).and(after.askedOnly.implies(askedOnly))
      .and(after.askedInstall.implies(askedInstall)).and(after.cmdRemove.implies(cmdRemove)),
    ({runsNext}) => runsNext.not()),
  r.stepLaw('an engine is asked to give every site only where the person allows every site',
    (_, after) => after.only.not(), ({asksOnly, asksInstall, onlyNext}) => asksOnly.or(asksInstall).and(onlyNext.not())),
  r.stepLaw('an engine installs the extension with the access the person allows',
    ({onlyNext}, after) => onlyNext.implies(after.cmdInstallOnly), ({asksInstall}) => asksInstall),
]

const verdict = (bug: Bugs = {}) => {
  const r = library(bug)
  return proveSteps(r, laws(r), steps(r))
}

let failed = false
const shipping = verdict()
const sound = shipping.proven && shipping.checked
console.log(`${sound ? 'proven' : 'NOT PROVEN'}: ${laws(library()).length} laws and ${steps(library()).length} step laws`)
if (!sound) { failed = true; console.log(JSON.stringify(shipping, null, 2).slice(0, 4000)) }
// The law each mutant breaks, with a state the prover breaks it from. ExtensionLibraryTests break the first three from
// the start on the compiled core.
const mutants: [keyof Bugs, string][] = [
  ['followsEcho', 'a report that repeats'], ['takesBack', 'a report never brings back'], ['losesLost', 'a copy missing from'],
  ['wakesEngine', 'nothing new is asked'], ['installsWithAll', 'an engine installs the extension'],
]
for (const [bug, law] of mutants) {
  const broken = verdict({[bug]: true}) as {proven: boolean, goal?: string, stuck?: string}
  const refused = !broken.proven && broken.stuck === 'sat' && !!broken.goal?.startsWith(law)
  console.log(`${refused ? 'refused' : 'ACCEPTED'}: ${bug}`)
  if (!refused) failed = true
}
process.exit(failed ? 1 : 0)
