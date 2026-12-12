// Kernel-checked laws of the ad-block lifecycle, with the bugs they rule out.
//
// Scope: gdp-wired proves laws of these TypeScript rules, not of the C# and Swift they describe. Each rule is
// written step for step from the shipping code, so a law proven here holds for every interleaving of the modeled
// transitions; that the code takes those transitions is what FilterLibraryTests, ContentFilterTests and
// BrowserContentBlockingTests check on the compiled binaries.
//
// Model 1: FilterLibrary (OhmKernel/src/OhmKernel/Application/ContentBlocking/FilterLibrary*.cs) and the
// PageResources cache of ContentFilter.cs.
// - A preference change is one step: ApplySubscriptionChange mutates preferences under engineLoadGate ->
//   protectedLoadGate, and RebuildEngine/BuildEngine/BuildProtectedScriptlets read preferences and decide under
//   those same locks, so no worker can install or prune from a snapshot superseded by a preference edit. `lists`
//   says what they become: new lists, the ones the engine in force compiles, the ones the build in flight compiles,
//   or others an earlier compile saved.
// - The engine filter: `engineWanted`, the slot, and RebuildEngine on SlotAddress, on Reading's first ask, on a
//   list change, and when a build ends with `engineRebuildWanted`. With no engine in force it loads the wanted
//   lists' `.dat` at once, even while a build of other lists is in flight; only a build of those very lists, which
//   loads the same `.dat`, holds it back. `savedMatchesWanted` says the wanted lists have a `.dat` that loads.
// - BuildEngine's end: `buildFinish` puts the filter in force only through the fence `engineWanted && !stopped &&
//   IsWantedEngine(key)` (`buildMatchesWanted`), saves only the wanted lists' filter, and never once stopped (its
//   `shouldSave` fence `!stopped && IsWantedEngine(key)`), and prunes other `.dat`s only
//   once it is in force, keeping the wanted ones. It saves, installs and prunes under engineLoadGate, and Stop
//   takes engineLoadGate before setting `stopped`, so neither RebuildEngine nor Stop lands between them and it is
//   the one step the model takes. `buildFailed` is
//   IsBuildFailure or a `.dat` that does not write: nothing goes in force or on disk. A build that finds any input's
//   copy no longer the one its digest names (InputTexts) is the list change that replaced it, then `buildStale`:
//   a failure that never leaves a filter under the old key, and rebuilds once a copy was written meanwhile: by
//   that list change, or by DiscardMismatchedCopy forgetting a copy the device lacks with no write since. A build of the wanted lists cannot fail while their `.dat` loads, since it loads
//   that first.
// - The protected pages' scriptlet filter: RebuildProtectedScriptlets on every RebuildEngine, which retires one
//   for other catalog copies at once, and BuildProtectedScriptlets' fence `!stopped && key == wanted`. `catalog`
//   says how a list change moves the catalog copies it compiles. A failed protected build counts as never ending
//   the need for one, so the model rebuilds where the code keeps the failed key: more runs, not fewer.
// - Memory pressure: ClearCaches on every filter and drops the link-tracking cache; critical pressure also evicts
//   the engine without a slot (unless an active engine has a replacement compiling, so navigations keep its
//   scriptlets until the rebuild finishes), and never the protected filter, so a protected page never loses its scriptlets.
// - The caches: one PageResources lookup and one link-tracking parse at a time, each inserting only under the
//   epoch it read (ClearCaches' epoch, `linkTrackingReleases`); pressure bumps both, and a new engine has a cache
//   and an epoch of its own. `cap` is MaxCachedPages.
// - Retire: a filter replaced while a reader holds the engine waits in retiredEngines for the last reader.
// Model 2: BrowserPageScriptletSession.navigating (OhmShared/Infrastructure/WebKit/ContentBlocking/
// BrowserPageScriptletSession.swift): UTF-8 byte equality (an NFC source and its NFD twin differ), and a script
// something else removed from the WKUserContentController counts as not installed.
//
// Run: NODE_PATH=~/.bun/install/global/node_modules bun run OhmKernel/proofs/content-blocking/filter-lifecycle.proof.ts
// Exits 0 only when every law is proven and kernel-checked, no short run of the shipping rules breaks a step law,
// and every mutant is refused by the prover at its law and broken by a concrete run from the start.

import {bool, min, nat, oneOf, proveSteps, rule, same, type Verdict, when} from 'gdp-wired'

// MARK: - Model 1: FilterLibrary engine and protected scriptlets

const events = ['attachSlot', 'readBegin', 'readEnd', 'preferenceChange', 'buildFinish', 'buildFailed', 'buildStale',
  'handoffRebuild', 'protectedBuildFinish', 'protectedBuildFailed', 'lookupStart', 'lookupFinish', 'linkParseStart',
  'linkParseFinish', 'pressureWarning', 'pressureCritical', 'stop'] as const
const listChanges = ['fresh', 'inForce', 'compiling', 'saved'] as const
const catalogChanges = ['same', 'fresh', 'compiling'] as const

type Bugs = {
  evictsAttachedSlot?: boolean, evictsActiveDuringBuild?: boolean, evictsActiveDuringHandoff?: boolean,
  readBlocksOnHandoff?: boolean, resurrectsAfterEvict?: boolean, leaksRetiredEngine?: boolean, uncappedCache?: boolean,
  evictsProtected?: boolean, staleGenerationWins?: boolean, staleMissRepopulates?: boolean, asyncOnlyAfterEvict?: boolean,
  blockedByStaleBuild?: boolean, staleBuildDeletesDat?: boolean, staleLinkParseRefills?: boolean, savesAfterStop?: boolean,
}

const filterLibrary = (name: string, bug: Bugs = {}) => rule(name)
  .params({cap: nat})
  .pre(({cap}) => cap.atLeast(1))
  .inputs({ev: oneOf(...events), lists: oneOf(...listChanges), catalog: oneOf(...catalogChanges)})
  .state({
    engineLoaded: bool.from(false), engineCurrent: bool.from(false), engineWanted: bool.from(false),
    slotAttached: bool.from(false), savedMatchesWanted: bool.from(false), stopped: bool.from(false),
    building: bool.from(false), buildMatchesWanted: bool.from(false), handoff: bool.from(false),
    protectedLoaded: bool.from(false), buildingProtected: bool.from(false), protectedBuildMatchesWanted: bool.from(false),
    readers: 0, retired: 0,
    cacheEntries: 0, lookupInFlight: bool.from(false), lookupMatchesEpoch: bool.from(false),
    linkCacheLoaded: bool.from(false), linkParseInFlight: bool.from(false), linkParseMatchesEpoch: bool.from(false),
  })
  .flags(({ev, lists, catalog, engineLoaded, engineCurrent, engineWanted, slotAttached, savedMatchesWanted, stopped,
    building, buildMatchesWanted, handoff, protectedLoaded, buildingProtected, protectedBuildMatchesWanted, readers,
    lookupInFlight, lookupMatchesEpoch, linkCacheLoaded, linkParseInFlight, linkParseMatchesEpoch}) => {
    const live = stopped.not()
    const attach = ev.is('attachSlot')
    const read = ev.is('readBegin')
    const end = ev.is('readEnd').and(readers.gt(0))
    const prefs = ev.is('preferenceChange')
    const critical = ev.is('pressureCritical')
    const pressure = ev.is('pressureWarning').or(critical)
    // The wanted lists after a list change.
    const toInForce = prefs.and(lists.is('inForce')).and(engineLoaded)
    const toCompiling = prefs.and(lists.is('compiling')).and(building)
    const currentMid = toInForce.or(prefs.not().and(engineCurrent))
    // A filter put in force was saved first and is pruned only when another replaces it.
    const savedMid = when(prefs, toInForce.or(lists.is('saved')), savedMatchesWanted)
    const buildMatchesMid = toCompiling.or(prefs.not().and(buildMatchesWanted))
    // BuildEngine's end. Mutant B is the old fence, which forgot memory pressure let go of the engine; mutant F
    // puts in force whatever finished, so an A -> B build lands after the lists went back to A.
    const finish = ev.is('buildFinish').and(building)
    const failable = building.and(buildMatchesWanted.and(savedMatchesWanted).not())
    const failed = ev.is('buildFailed').and(failable)
    const stale = ev.is('buildStale').and(failable)
    const ended = finish.or(failed).or(stale)
    const stillBuilding = building.and(ended.not())
    const install = finish.and(live)
      .and(bug.resurrectsAfterEvict ? live : engineWanted)
      .and(bug.staleGenerationWins ? live : buildMatchesWanted)
    // `engineRebuildWanted` or RereadsStale: when a build ends superseded or
    // stale and the engine in force does not match the wanted lists, BuildEngine
    // sets `engineLoading = true` (`handoff`) before calling RebuildEngine.
    const again = ended.and(live).and(engineWanted).and(buildMatchesWanted.not().or(stale)).and(engineCurrent.not())
    const handoffRuns = ev.is('handoffRebuild').and(handoff)
    // RebuildEngine runs: SlotAddress always, Reading on the first ask or while
    // `engineLoading` (`handoff`) is set with no active engine yet, a list change
    // once wanted, and when the handoff reaches RebuildEngine. Mutant R waits on
    // `handoff` even when an active engine is already loaded.
    const firstRead = read.and(engineWanted.not().or(bug.readBlocksOnHandoff ? handoff : engineLoaded.not().and(handoff)))
    const rebuilds = live.and(attach.or(firstRead).or(prefs.and(engineWanted)).or(handoffRuns.and(engineWanted)))
    const pending = rebuilds.and(currentMid.not())
    // `load = engine is null && key != buildingEngineKey`, then the saved filter loads before the ask reads.
    // Mutant H only ever starts a worker; mutant L is the old `buildingEngineKey is not null` return, which made
    // a page wait out a stale build.
    const loadable = engineLoaded.not().and(stillBuilding.and(buildMatchesMid).not())
      .and(bug.blockedByStaleBuild ? stillBuilding.not() : live)
    const restores = bug.asyncOnlyAfterEvict ? live.and(live.not()) : pending.and(loadable).and(savedMid)
    const starts = pending.and(restores.not()).and(stillBuilding.not())
    // Mutant A evicts even when Chromium's native slot holds the filter;
    // mutant P evicts an active filter while a replacement compiles;
    // mutant Q evicts an active filter during the `engineLoading` handoff.
    const keepForBuild = bug.evictsActiveDuringBuild ? live.and(live.not()) : engineLoaded.and(building)
    const keepForHandoff = bug.evictsActiveDuringHandoff
      ? live.and(live.not())
      : engineLoaded.and(handoff.or(engineCurrent.not()))
    const evict = bug.evictsAttachedSlot
      ? critical
      : critical.and(slotAttached.not()).and(keepForBuild.not()).and(keepForHandoff.not())
    const handoffClears = rebuilds.or(handoffRuns).or(attach).or(prefs.and(engineWanted))
    const currentAfter = install.or(restores).or(evict.not().and(currentMid))
    // RebuildProtectedScriptlets, on every RebuildEngine and after a protected build superseded meanwhile; a list
    // change of the catalog copies retires the one in force at once. Mutant E evicts it on critical pressure.
    const protectedFinish = ev.is('protectedBuildFinish').and(buildingProtected)
    const protectedEnded = protectedFinish.or(ev.is('protectedBuildFailed').and(buildingProtected))
    const protectedStill = buildingProtected.and(protectedEnded.not())
    const catalogMoves = live.and(prefs).and(catalog.is('same').not())
    const protectedMatchesMid = when(catalogMoves, catalog.is('compiling').and(buildingProtected), protectedBuildMatchesWanted)
    const protectedReplaced = protectedEnded.and(live).and(protectedBuildMatchesWanted)
    const protectedInstall = protectedFinish.and(live).and(protectedBuildMatchesWanted)
    const protectedDrops = catalogMoves.or(protectedReplaced).or(bug.evictsProtected ? critical : live.and(live.not()))
    const protectedAgain = protectedEnded.and(live).and(protectedBuildMatchesWanted.not()).and(protectedLoaded.not())
    const protectedStarts = live.and(rebuilds.or(prefs).or(protectedAgain))
      .and(protectedDrops.not().and(protectedLoaded).not()).and(protectedStill.not())
    // Retire(filter): disposed at once with no reader, else parked until the last reader leaves.
    const engineRetires = install.or(evict).and(engineLoaded)
    const protectedRetires = protectedDrops.and(protectedLoaded)
    const lookupStarts = ev.is('lookupStart').and(engineLoaded).and(lookupInFlight.not())
    const lookupEnds = ev.is('lookupFinish').and(lookupInFlight)
    // Mutant G keeps whatever the lookup found, even in a cache ClearCaches emptied meanwhile.
    const inserts = lookupEnds.and(engineLoaded).and(bug.staleMissRepopulates ? lookupEnds : lookupMatchesEpoch)
    // ClearCaches on pressure, or another engine in force, whose cache is its own and empty.
    const clears = pressure.or(install).or(restores).or(evict)
    // LinkTrackingFilters: a miss parses the copy holding no lock, and keeps it only under the
    // `linkTrackingReleases` it read. Mutant N keeps a parse that pressure overtook.
    const linkStarts = ev.is('linkParseStart').and(linkCacheLoaded.not()).and(linkParseInFlight.not())
    const linkEnds = ev.is('linkParseFinish').and(linkParseInFlight)
    const linkFills = linkEnds.and(bug.staleLinkParseRefills ? linkEnds : linkParseMatchesEpoch)
    return {
      attach, read, end, prefs, critical, pressure, finish, ended, stillBuilding, install, restores, starts, evict,
      again, handoffClears, currentAfter, savedMid, buildMatchesMid, protectedStill, protectedMatchesMid,
      protectedInstall, protectedDrops, protectedStarts, engineRetires, protectedRetires, lookupStarts, lookupEnds,
      inserts, clears, linkStarts, linkEnds, linkFills, stopping: ev.is('stop'), lastReader: readers.eq(1).and(end),
    }
  })
  .step(({cap, engineLoaded, engineWanted, slotAttached, stopped, buildMatchesWanted, handoff, protectedLoaded, readers,
    retired, cacheEntries, lookupInFlight, lookupMatchesEpoch, linkCacheLoaded, linkParseInFlight, linkParseMatchesEpoch,
    attach, read, end, finish, ended, stillBuilding, install, restores, starts, evict, again, handoffClears,
    currentAfter, savedMid, buildMatchesMid, protectedStill, protectedMatchesMid, protectedInstall, protectedDrops,
    protectedStarts, engineRetires, protectedRetires, lookupStarts, lookupEnds, inserts, clears, pressure, linkStarts,
    linkEnds, linkFills, stopping, lastReader}) => {
    const parked = when(engineRetires.and(readers.gt(0)), 1, 0).plus(when(protectedRetires.and(readers.gt(0)), 1, 0))
    // Mutant C forgets to dispose retiredEngines when the last reader leaves.
    const drained = bug.leaksRetiredEngine ? retired : 0
    const cached = bug.uncappedCache ? cacheEntries.plus(1) : min(cacheEntries.plus(1), cap)
    // A compile of the wanted lists saves them, unless the library stopped. Mutant M is the old SaveEngine, which
    // deleted every other `.dat` even for a build turned away, so the wanted lists' `.dat` went with it; mutant O
    // drops `!stopped` from `shouldSave`, so a build that ends after Stop still writes in the folder.
    const saved = bug.staleBuildDeletesDat
      ? finish.and(install).or(finish.not().and(savedMid))
      : finish.and(bug.savesAfterStop ? buildMatchesWanted : buildMatchesWanted.and(stopped.not())).or(savedMid)
    return {
      engineLoaded: install.or(restores).or(evict.not().and(engineLoaded)),
      engineCurrent: currentAfter,
      engineWanted: attach.or(read).or(evict.not().and(engineWanted)),
      slotAttached: attach.or(slotAttached),
      savedMatchesWanted: saved,
      stopped: stopping.or(stopped),
      building: starts.or(stillBuilding),
      buildMatchesWanted: starts.or(buildMatchesMid),
      handoff: again.or(handoff.and(handoffClears.not())),
      protectedLoaded: protectedInstall.or(protectedDrops.not().and(protectedLoaded)),
      buildingProtected: protectedStarts.or(protectedStill),
      protectedBuildMatchesWanted: protectedStarts.or(protectedMatchesMid),
      readers: when(read, readers.plus(1), when(end, readers.minus(1), readers)),
      retired: when(lastReader, drained, retired.plus(parked)),
      cacheEntries: when(clears, 0, when(inserts, cached, cacheEntries)),
      lookupInFlight: lookupStarts.or(lookupEnds.not().and(lookupInFlight)),
      lookupMatchesEpoch: lookupStarts.or(clears.not().and(lookupMatchesEpoch)),
      linkCacheLoaded: pressure.not().and(linkFills.or(linkCacheLoaded)),
      linkParseInFlight: linkStarts.or(linkEnds.not().and(linkParseInFlight)),
      linkParseMatchesEpoch: linkStarts.or(pressure.not().and(linkParseMatchesEpoch)),
    }
  })

const engine = filterLibrary('FilterLibrary lifecycle')
type Library = typeof engine

const engineLaws = (r: Library) => ({
  cacheBounded: r.law('the PageResources cache never exceeds its cap', ({cacheEntries, cap}) => cacheEntries.atMost(cap)),
  noOrphanCache: r.law('an unloaded engine has no cached pages', ({engineLoaded, cacheEntries}) => engineLoaded.not().implies(cacheEntries.eq(0))),
  loadedIsWanted: r.law('a loaded engine is always wanted', ({engineLoaded, engineWanted}) => engineLoaded.implies(engineWanted)),
  slotIsWanted: r.law('an attached Chromium slot keeps the engine wanted', ({slotAttached, engineWanted}) => slotAttached.implies(engineWanted)),
  noLeak: r.law('with no reader every retired filter is disposed', ({readers, retired}) => readers.eq(0).implies(retired.eq(0))),
  // The helpers the `.dat` restore stands on: Reading asks RebuildEngine only the first time, so a wanted engine
  // with a saved filter must already be in force or loading it. A failed compile leaves one wanted with nothing.
  currentIsLoaded: r.law('an engine that answers the lists is loaded', ({engineCurrent, engineLoaded}) => engineCurrent.implies(engineLoaded)),
  savedIsServed: r.law('a wanted engine of a running library with a saved filter is loaded, compiling those lists, or handing off',
    ({engineWanted, stopped, engineLoaded, savedMatchesWanted, building, buildMatchesWanted, handoff}) =>
      engineWanted.and(stopped.not()).and(engineLoaded.not()).and(savedMatchesWanted)
        .implies(building.and(buildMatchesWanted).or(handoff))),
})

const engineSteps = (r: Library) => ({
  critical: r.stepLaw('critical pressure empties the caches, keeps the protected filter, and evicts the engine only without a slot or active replacement',
    ({slotAttached, engineLoaded, engineCurrent, engineWanted, building, handoff, protectedLoaded}, after) => {
      const kept = slotAttached.or(engineLoaded.and(building.or(handoff).or(engineCurrent.not())))
      return after.cacheEntries.eq(0).and(after.linkCacheLoaded.not())
        .and(protectedLoaded.implies(after.protectedLoaded)).and(after.protectedLoaded.implies(protectedLoaded))
        .and(kept.not().implies(after.engineLoaded.not().and(after.engineWanted.not())))
        .and(kept.implies(
          engineLoaded.implies(after.engineLoaded).and(after.engineLoaded.implies(engineLoaded))
            .and(engineWanted.implies(after.engineWanted)).and(after.engineWanted.implies(engineWanted))))
    },
    ({ev}) => ev.is('pressureCritical')),
  restore: r.stepLaw('a read with a saved .dat and no engine loads it before it answers, whatever other lists compile',
    (_, after) => after.engineLoaded.and(after.engineCurrent),
    ({ev, savedMatchesWanted, engineLoaded, building, buildMatchesWanted, stopped}) =>
      ev.is('readBegin').and(savedMatchesWanted).and(engineLoaded.not()).and(stopped.not())
        .and(building.and(buildMatchesWanted).not())),
  generation: r.stepLaw('a build of lists no longer wanted never changes the engine in force',
    ({engineLoaded, engineCurrent}, after) =>
      after.engineLoaded.implies(engineLoaded).and(engineLoaded.implies(after.engineLoaded))
        .and(after.engineCurrent.implies(engineCurrent)).and(engineCurrent.implies(after.engineCurrent)),
    ({ev, buildMatchesWanted}) => ev.is('buildFinish').and(buildMatchesWanted.not())),
  keepsSaved: r.stepLaw('a build that ends, put in force or not, never deletes the wanted lists\' .dat',
    (_, after) => after.savedMatchesWanted,
    ({ev, savedMatchesWanted}) => ev.is('buildFinish').or(ev.is('buildFailed')).or(ev.is('buildStale')).and(savedMatchesWanted)),
  stoppedFinish: r.stepLaw('a build that ends in a stopped library neither saves nor puts a filter in force',
    ({savedMatchesWanted, engineLoaded}, after) =>
      after.savedMatchesWanted.implies(savedMatchesWanted).and(savedMatchesWanted.implies(after.savedMatchesWanted))
        .and(after.engineLoaded.implies(engineLoaded)).and(engineLoaded.implies(after.engineLoaded)),
    ({ev, stopped}) => ev.is('buildFinish').and(stopped)),
  protectedGeneration: r.stepLaw('a protected build of copies no longer wanted never changes the protected filter',
    ({protectedLoaded}, after) => protectedLoaded.implies(after.protectedLoaded).and(after.protectedLoaded.implies(protectedLoaded)),
    ({ev, protectedBuildMatchesWanted}) => ev.is('protectedBuildFinish').and(protectedBuildMatchesWanted.not())),
  epoch: r.stepLaw('a lookup ClearCaches overtook never grows the cache',
    ({cacheEntries}, after) => after.cacheEntries.atMost(cacheEntries),
    ({ev, lookupMatchesEpoch}) => ev.is('lookupFinish').and(lookupMatchesEpoch.not())),
  linkEpoch: r.stepLaw('a link-tracking parse memory pressure overtook never refills the cache',
    ({linkCacheLoaded}, after) => after.linkCacheLoaded.implies(linkCacheLoaded),
    ({ev, linkParseMatchesEpoch}) => ev.is('linkParseFinish').and(linkParseMatchesEpoch.not())),
  activeReadNoHandoffBlock: r.stepLaw('a read with an active engine never enters RebuildEngine during a handoff',
    (_, after) => after.handoff,
    ({ev, engineLoaded, handoff, stopped}) => ev.is('readBegin').and(engineLoaded).and(handoff).and(stopped.not())),
})

// MARK: - Model 2: BrowserPageScriptletSession

// `siteA_nfc` and `siteA_nfd` are one site's scriptlets in two Unicode normalizations: canonically equivalent,
// different code units. Swift's String `==` holds them equal; the session compares their UTF-8 bytes.
const sources = ['none', 'siteA_nfc', 'siteA_nfd', 'siteB'] as const
const Source = oneOf(...sources)

type SessionBugs = {alwaysChurnsNonempty?: boolean, canonicalEquivalence?: boolean, ignoresExternalClear?: boolean}

const scriptletSession = (name: string, bug: SessionBugs = {}) => rule(name)
  .inputs({ev: oneOf('navigate', 'externalClear'), target: Source})
  .state({
    controllerHasInstalled: bool.from(false),
    installedSource: Source.from('none'),
    actualControllerSource: Source.from('none'),
    rebuilt: bool.from(false),
    controllerModified: bool.from(false),
  })
  .flags(({ev, target, controllerHasInstalled, installedSource}) => {
    const navigate = ev.is('navigate')
    // `installed` counts only while `controller.userScripts` holds it by identity. Mutant K trusts it anyway.
    const stillPresent = (bug.ignoresExternalClear ? navigate : controllerHasInstalled).and(installedSource.is('none').not())
    // Mutant J is `installed?.source != wanted` on Swift Strings, which ignores normalization.
    const equal = bug.canonicalEquivalence
      ? same(installedSource, target)
        .or(installedSource.is('siteA_nfc').and(target.is('siteA_nfd')))
        .or(installedSource.is('siteA_nfd').and(target.is('siteA_nfc')))
      : same(installedSource, target)
    // `(installed?.source ?? "").utf8.elementsEqual(source.utf8)`. Mutant I is the first guard
    // (`installed != nil || !source.isEmpty`): every navigation with scriptlets rebuilds.
    const keeps = target.is('none').and(stillPresent.not())
      .or(bug.alwaysChurnsNonempty ? target.is('none').and(target.is('none').not()) : stillPresent.and(equal))
    const changes = navigate.and(keeps.not())
    return {navigate, keeps, changes, clear: ev.is('externalClear'), rebuilds: changes.and(stillPresent)}
  })
  .step(({target, controllerHasInstalled, installedSource, actualControllerSource, navigate, changes, clear, rebuilds}) => ({
    controllerHasInstalled: when(changes, target.is('none').not(), clear.not().and(controllerHasInstalled)),
    // A navigation that keeps nothing forgets a script the controller lost (`installed = nil`).
    installedSource: when(changes.or(navigate.and(target.is('none'))), target, installedSource),
    actualControllerSource: when(changes, target, when(clear, 'none', actualControllerSource)),
    rebuilt: rebuilds,
    controllerModified: changes,
  }))

const session = scriptletSession('BrowserPageScriptletSession')
type Session = typeof session

const sessionLaws = (r: Session) => ({
  laws: {
    tracks: r.law('a script the controller holds is the one the session installed',
      ({controllerHasInstalled, installedSource, actualControllerSource}) =>
        controllerHasInstalled.implies(same(actualControllerSource, installedSource).and(installedSource.is('none').not()))),
    cleared: r.law('without the session\'s script the controller runs no scriptlets',
      ({controllerHasInstalled, actualControllerSource}) => controllerHasInstalled.not().implies(actualControllerSource.is('none'))),
  },
  steps: {
    installs: r.stepLaw('a navigation leaves exactly the target\'s scriptlets in the controller',
      ({target}, after) => same(after.actualControllerSource, target).and(same(after.installedSource, target)),
      ({ev}) => ev.is('navigate')),
    keeps: r.stepLaw('a navigation to the exact source still installed touches nothing',
      (_, after) => after.rebuilt.not().and(after.controllerModified.not()),
      ({ev, target, controllerHasInstalled, installedSource}) =>
        ev.is('navigate').and(controllerHasInstalled).and(same(installedSource, target))),
    normalization: r.stepLaw('a navigation from the NFC source to its NFD twin installs the NFD one',
      (_, after) => after.actualControllerSource.is('siteA_nfd'),
      ({ev, target, installedSource}) => ev.is('navigate').and(installedSource.is('siteA_nfc')).and(target.is('siteA_nfd'))),
  },
})

// MARK: - Concrete runs

type St = Record<string, unknown>
type Run = {params: Record<string, unknown>, trace: string[]}
type Breaks = (before: St, request: St, after: St) => boolean

// For each of `breaks`, the shortest run from the start, on the compiled rule, whose last step breaks it; states
// seen once, so one search serves every law.
const shortestRuns = <K extends string>(r: Library | Session, params: Record<string, unknown>, requests: [string, St][],
  breaks: Record<K, Breaks>, depth: number): Partial<Record<K, Run>> => {
  const runs: Partial<Record<K, Run>> = {}
  const open = () => (Object.keys(breaks) as K[]).filter(key => runs[key] == null)
  const any = r as Library
  const m = any.compiled()
  const p = any.encodeParams(params as never)
  const steps = requests.map(([label, input]) => [label, input, any.encodeInput(input as never)] as const)
  let frontier: [unknown, string[]][] = [[m.init(p), []]]
  const seen = new Set([JSON.stringify(any.decode(frontier[0][0] as never))])
  for (let d = 0; d < depth && frontier.length > 0 && open().length > 0; d++) {
    const next: [unknown, string[]][] = []
    for (const [st, trace] of frontier) {
      const before = any.decode(st as never)
      for (const [label, input, enc] of steps) {
        const after = m.step(p, structuredClone(st) as never, enc)
        const decoded = any.decode(after as never)
        for (const key of open()) if (breaks[key](before, input, decoded)) runs[key] = {params, trace: [...trace, label]}
        const key = JSON.stringify(decoded)
        if (!seen.has(key)) { seen.add(key); next.push([after, [...trace, label]]) }
      }
    }
    frontier = next
  }
  return runs
}
const shortestRun = (r: Library | Session, params: Record<string, unknown>, requests: [string, St][], broken: Breaks,
  depth: number) => shortestRuns(r, params, requests, {broken}, depth).broken

const libraryRequests: [string, St][] = events.flatMap(ev => ev === 'preferenceChange'
  ? listChanges.flatMap(lists => catalogChanges.map(catalog => [`prefs(${lists}, ${catalog})`, {ev, lists, catalog}] as [string, St]))
  : [[ev, {ev, lists: 'fresh', catalog: 'same'}] as [string, St]])
const sessionRequests: [string, St][] = [['externalClear', {ev: 'externalClear', target: 'none'}],
  ...sources.map(target => [`nav(${target})`, {ev: 'navigate', target}] as [string, St])]

// Each law as a check on decoded states, so a run is judged by the same claim the prover refused.
type LawKey = keyof ReturnType<typeof engineLaws>
type StepKey = keyof ReturnType<typeof engineSteps>
const libraryLawBreaks: Record<LawKey, (s: St, cap: number) => boolean> = {
  cacheBounded: (s, cap) => (s.cacheEntries as number) > cap,
  noOrphanCache: s => !s.engineLoaded && s.cacheEntries !== 0,
  loadedIsWanted: s => !!s.engineLoaded && !s.engineWanted,
  slotIsWanted: s => !!s.slotAttached && !s.engineWanted,
  noLeak: s => s.readers === 0 && s.retired !== 0,
  currentIsLoaded: s => !!s.engineCurrent && !s.engineLoaded,
  savedIsServed: s => !!s.engineWanted && !s.stopped && !s.engineLoaded && !!s.savedMatchesWanted
    && !((s.building && s.buildMatchesWanted) || s.handoff),
}
const libraryStepBreaks: Record<StepKey, Breaks> = {
  critical: (b, q, a) => {
    const kept = !!b.slotAttached || (!!b.engineLoaded && (!!b.building || !!b.handoff || !b.engineCurrent))
    return q.ev === 'pressureCritical' && (a.cacheEntries !== 0 || !!a.linkCacheLoaded
      || a.protectedLoaded !== b.protectedLoaded || (!kept && (!!a.engineLoaded || !!a.engineWanted))
      || (kept && (a.engineLoaded !== b.engineLoaded || a.engineWanted !== b.engineWanted)))
  },
  restore: (b, q, a) => q.ev === 'readBegin' && !!b.savedMatchesWanted && !b.engineLoaded && !b.stopped
    && !(b.building && b.buildMatchesWanted) && !(a.engineLoaded && a.engineCurrent),
  generation: (b, q, a) => q.ev === 'buildFinish' && !b.buildMatchesWanted
    && (a.engineLoaded !== b.engineLoaded || a.engineCurrent !== b.engineCurrent),
  keepsSaved: (b, q, a) => ['buildFinish', 'buildFailed', 'buildStale'].includes(q.ev as string) && !!b.savedMatchesWanted
    && !a.savedMatchesWanted,
  stoppedFinish: (b, q, a) => q.ev === 'buildFinish' && !!b.stopped
    && (a.savedMatchesWanted !== b.savedMatchesWanted || a.engineLoaded !== b.engineLoaded),
  protectedGeneration: (b, q, a) => q.ev === 'protectedBuildFinish' && !b.protectedBuildMatchesWanted
    && a.protectedLoaded !== b.protectedLoaded,
  epoch: (b, q, a) => q.ev === 'lookupFinish' && !b.lookupMatchesEpoch && (a.cacheEntries as number) > (b.cacheEntries as number),
  linkEpoch: (b, q, a) => q.ev === 'linkParseFinish' && !b.linkParseMatchesEpoch && !!a.linkCacheLoaded && !b.linkCacheLoaded,
  activeReadNoHandoffBlock: (b, q, a) => q.ev === 'readBegin' && !!b.engineLoaded && !!b.handoff && !b.stopped && !a.handoff,
}
type SessionStepKey = keyof ReturnType<typeof sessionLaws>['steps']
const sessionStepBreaks: Record<SessionStepKey, Breaks> = {
  installs: (_, q, a) => q.ev === 'navigate' && (a.actualControllerSource !== q.target || a.installedSource !== q.target),
  keeps: (b, q, a) => q.ev === 'navigate' && !!b.controllerHasInstalled && b.installedSource === q.target
    && (!!a.rebuilt || !!a.controllerModified),
  normalization: (b, q, a) => q.ev === 'navigate' && b.installedSource === 'siteA_nfc' && q.target === 'siteA_nfd'
    && a.actualControllerSource !== 'siteA_nfd',
}

// MARK: - Checks

type Row = {model: string, claim: string, expect: 'proven' | 'refuted', ok: boolean, detail: string}
const rows: Row[] = []
const opts = {search: false} as const
const cap = 2
const depth = 8

const prove = (model: string, verdict: Verdict, claims: string[]) => {
  const ok = verdict.proven === true && verdict.checked === true
  for (const claim of claims)
    rows.push({model, claim, expect: 'proven', ok, detail: ok ? 'proven, kernel-checked' : `${verdict.goal ?? '?'} (${verdict.stuck ?? '?'})`})
}

// No short run of the shipping rule breaks a step law: the concrete checks agree with what was proven.
const unbroken = (model: string, key: string, run: Run | undefined) => rows.push({model, claim: `no run of ${depth} steps breaks '${key}'`,
  expect: 'proven', ok: run == null, detail: run == null ? 'none found' : run.trace.join(' > ')})

// A mutant counts as caught only when the prover refuses it at the law it breaks and a concrete run from the
// start breaks that law: the `expected` run, when one is named.
const refute = (model: string, claim: string, target: string, verdict: Verdict, run: Run | undefined, expected?: string) => {
  const ok = verdict.proven === false && verdict.goal?.startsWith(target) === true && run != null
    && (expected == null || run.trace.join(' > ') === expected)
  rows.push({model, claim, expect: 'refuted', ok, detail: ok
    ? `refuted at '${verdict.goal}'; run: ${run!.trace.join(' > ')}`
    : `proven=${verdict.proven}, goal=${verdict.goal}, run=${run?.trace.join(' > ') ?? 'none'}`})
}

// Model 1, shipping: seven invariants and eight step laws, together.
{
  const laws = Object.values(engineLaws(engine))
  const steps = Object.values(engineSteps(engine))
  prove('FilterLibrary', proveSteps(engine, laws, steps, opts), [...laws, ...steps].map(law => law.name))
  const runs = shortestRuns(engine, {cap}, libraryRequests, libraryStepBreaks, depth)
  for (const key of Object.keys(libraryStepBreaks) as StepKey[]) unbroken('FilterLibrary', key, runs[key])
}

// Model 1, mutants. A step law's mutant is held to every invariant but the one it breaks first, if any.
const mutants: [string, Bugs, {law: LawKey} | {step: StepKey, breaksFirst?: LawKey, run?: string}][] = [
  ['A evicts_attached_slot', {evictsAttachedSlot: true}, {law: 'slotIsWanted'}],
  ['A evicts_attached_slot (step law)', {evictsAttachedSlot: true}, {step: 'critical', breaksFirst: 'slotIsWanted'}],
  ['B resurrects_after_evict', {resurrectsAfterEvict: true}, {law: 'loadedIsWanted'}],
  ['C leaks_retired_engine', {leaksRetiredEngine: true}, {law: 'noLeak'}],
  ['D uncapped_cache', {uncappedCache: true}, {law: 'cacheBounded'}],
  ['E evicts_protected_filter', {evictsProtected: true}, {step: 'critical'}],
  ['F stale_generation_wins', {staleGenerationWins: true}, {step: 'generation'}],
  ['G stale_cache_miss_repopulates', {staleMissRepopulates: true}, {step: 'epoch'}],
  ['H async_only_after_evict', {asyncOnlyAfterEvict: true}, {step: 'restore', breaksFirst: 'savedIsServed'}],
  ['L blocked_by_stale_build', {blockedByStaleBuild: true}, {step: 'restore', breaksFirst: 'savedIsServed'}],
  ['M stale_build_deletes_dat', {staleBuildDeletesDat: true}, {step: 'keepsSaved'}],
  ['N stale_link_parse_refills', {staleLinkParseRefills: true}, {step: 'linkEpoch'}],
  ['O saves_after_stop', {savesAfterStop: true}, {step: 'stoppedFinish', run: 'readBegin > stop > buildFinish'}],
  ['P evicts_active_during_build', {evictsActiveDuringBuild: true}, {step: 'critical'}],
  ['Q evicts_active_during_handoff', {evictsActiveDuringHandoff: true}, {step: 'critical'}],
  ['R read_blocks_on_handoff', {readBlocksOnHandoff: true}, {step: 'activeReadNoHandoffBlock'}],
]
// A named run is searched among its own requests alone, so it is the run found.
const runRequests = (run?: string) => run == null ? libraryRequests
  : libraryRequests.filter(([label]) => run.split(' > ').includes(label))
for (const [label, bug, target] of mutants) {
  const m = filterLibrary(`mutant ${label}`, bug)
  const laws = engineLaws(m)
  if ('law' in target) {
    const broken = libraryLawBreaks[target.law]
    refute('FilterLibrary', `mutant ${label}`, laws[target.law].name, proveSteps(m, Object.values(laws), [], opts),
      shortestRun(m, {cap}, libraryRequests, (_, __, after) => broken(after, cap), depth))
  } else {
    const step = engineSteps(m)[target.step]
    const held = Object.entries(laws).filter(([key]) => key !== target.breaksFirst).map(([, law]) => law)
    refute('FilterLibrary', `mutant ${label}`, step.name, proveSteps(m, held, [step], opts),
      shortestRun(m, {cap}, runRequests(target.run), libraryStepBreaks[target.step], depth), target.run)
  }
}

// Model 2, shipping.
{
  const {laws, steps} = sessionLaws(session)
  prove('ScriptletSession', proveSteps(session, Object.values(laws), Object.values(steps), opts),
    [...Object.values(laws), ...Object.values(steps)].map(law => law.name))
  const runs = shortestRuns(session, {}, sessionRequests, sessionStepBreaks, depth)
  for (const key of Object.keys(sessionStepBreaks) as SessionStepKey[]) unbroken('ScriptletSession', key, runs[key])
}

// Model 2, mutants.
const sessionMutants: [string, SessionBugs, SessionStepKey][] = [
  ['I always_churns_nonempty', {alwaysChurnsNonempty: true}, 'keeps'],
  ['J canonical_equivalence_bug', {canonicalEquivalence: true}, 'normalization'],
  ['J canonical_equivalence_bug (install law)', {canonicalEquivalence: true}, 'installs'],
  ['K ignores_external_clear', {ignoresExternalClear: true}, 'installs'],
]
for (const [label, bug, target] of sessionMutants) {
  const m = scriptletSession(`mutant ${label}`, bug)
  const {laws, steps} = sessionLaws(m)
  refute('ScriptletSession', `mutant ${label}`, steps[target].name, proveSteps(m, Object.values(laws), [steps[target]], opts),
    shortestRun(m, {}, sessionRequests, sessionStepBreaks[target], depth))
}

// MARK: - Summary

const width = (key: keyof Row) => Math.max(key.length, ...rows.map(row => String(row[key]).length))
const cols: (keyof Row)[] = ['model', 'claim', 'expect', 'ok', 'detail']
const line = (cells: string[]) => '| ' + cells.map((cell, i) => cell.padEnd(width(cols[i]))).join(' | ') + ' |'
console.log(line(cols))
console.log('|' + cols.map(col => '-'.repeat(width(col) + 2)).join('|') + '|')
for (const row of rows) console.log(line(cols.map(col => col === 'ok' ? (row.ok ? 'PASS' : 'FAIL') : String(row[col]))))
const failed = rows.filter(row => !row.ok).length
console.log(failed === 0 ? `\nAll ${rows.length} checks passed.` : `\n${failed} of ${rows.length} checks FAILED.`)
process.exit(failed === 0 ? 0 : 1)
