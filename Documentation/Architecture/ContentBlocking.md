# Content blocking

Ohm blocks ads and trackers with filter lists in EasyList and uBlock Origin
syntax, matched by Brave's open-source engine,
[adblock-rust](https://github.com/brave/adblock-rust), which the core links as
its content filter (`OhmKernel/native/ContentFilter`). The core owns the lists,
their updates, the level blocking runs at and the sites where it is off, all of
them the same in every Space, and it produces what each engine enforces.

## Lists

`FilterList` in the core is the catalog, after wBlock's: uBlock Origin's own
lists, EasyList's, AdGuard's builds for uBlock Origin, Brave's first-party
filters, malware lists, regional lists and hosts files, each in a category
(`FilterListGroup`). A list is recommended or not, and is of a kind
(`ContentBlockKind`): ads, trackers, malware and scams, cookie notices, mobile
app banners, pop-ups, social widgets, chat widgets, AI features and other
annoyances. A list starts on when it is recommended and its kind starts on, or
when it is recommended for a language the device's reader prefers. What starts
on is what uBlock Origin and Brave turn on themselves: Brave starts with the
cookie notices and the app banners, uBlock Origin with the rest.

The person's choices, not the lists' states, are what the device keeps, and
only while they differ from how a list starts (`SetFilterList`). A kind's switch
(`SetFilterKind`) turns its recommended lists on alone, or all of them off, and
shows nothing the lists do not say. `FilterLists.IsCustomized` says any list
differs, and `ResetFilterLists` forgets every choice about them. When Ad Blocker
sync is on, filter choices, custom lists, My Filters and sites paused in open
Spaces sync across your devices (`AdBlockerSettings`); sites paused in a locked
Space stay on this device. `OhmKernel/proofs/content-blocking` proves these
rules.

A list applies everywhere, everywhere except on some sites, or on some sites
alone (`FilterListScope`, `SetFilterListScope`). A scope narrows each of the
list's rules as its text is prepared for a compile, and is part of that
compile's key, so both engines apply it alike.

The person can also add up to 30 lists by address or subscription link
(`AddCustomFilterList`), which turns on the catalog's own where it has the
list, or as text (`AddFilterListText`), name and categorize them
(`DescribeCustomFilterList`), turn each on or off and remove it, and keep their
own filters, in the lists' syntax and up to 512 KB, as My Filters
(`SetCustomFilters`). `CheckFilters` names the lines Ohm can't use and why. Both
are device preferences, kept by the device store, and apply beside the
catalog's lists. A list the person added takes its title from its `! Title:`
header until they name it. A hosts file's lines block the hosts they name.
`ExportFilterBackup` and `ImportFilterBackup` carry every choice in one file.

How a list stands is one value, `FilterListHealth`: waiting for its first copy,
current, failing or too large. How often lists update is another,
`FilterUpdateSchedule`; a list can also stay as it is (`SetFilterListUpdates`).
Neither holds back a list the device lacks.

Ohm never ships a copy of a list. The platform downloads what the core says is
due (`DueFilterDownloads`) from the list's maintainers, with the validators of
the copy it holds, and hands the result back (`FilterDownloadFetched`,
`FilterDownloadNotModified`, `FilterDownloadFailed`). It downloads over https
alone, redirects included, puts the parts a list includes from its own server
in their places, and stops one that grows past 15 MB (`FilterDownloadTooLarge`); the core refuses a list over that
size or 300,000 rules, keeps the copy it held, and Settings says so under the
list. It asks a minute after the app starts, every hour, and whenever the lists
change, so a list the person adds or turns on arrives at once. While a list is
missing, as on a new device, it asks as the app opens and every few seconds. It
asks for nothing while the device is offline and at once when it is back, so
being offline never counts as a failure. Settings' Update Now
makes every list due (`RefreshFilterLists`) and asks at once. The core hashes, counts
and writes a download before the turn that publishes it, never under the
app's lock. The core keeps each copy as a file in a
`ContentFilter` folder beside the session file, outside the session, its sync
and its recovery checkpoint. A list is due again when its `Expires` header
says, kept between twelve hours and a week and spread by a tenth so devices do
not ask at once; a failed download is retried later each time, from half an
hour, or from one to five minutes for one the device never had. A list with a
second official address (`FilterList.Mirror`) is asked for there at once when
the first fails. What only a missing list names is not blocked, however current
the others are: EasyList alone names Reddit's promoted posts. So a web page
served in a list's place is refused, and lists that arrived wait a few seconds
at most for the rest of their batch before they apply.

A list the person added as text can't be downloaded again, so its rules outlast
what the device keeps about it: when that doesn't read, or the text changed
without it, the text on the device stands, and a device that lost the text takes
it back from what it last synced.

The resources that scriptlets and redirect filters name are downloaded the same
way, from uBlock Origin's own release, which
`Scripts/control-plane/ublock-resources` converts into the engine's format and
publishes as a release asset. They are data the engine loads, not part of
Ohm's binary. Ohm's own scriptlets, which its baseline rules name, come with
them (`ohm-scriptlets.mjs`). Without them the engine runs no scriptlets: requests are still
blocked and elements hidden, but ads a page's own data carries, as YouTube's do,
still play. A maintainer releases them with
`ublock_resources.py publish`, and `ublock_resources.py published --require`
checks that what the app downloads is the pinned file.

uBlock Origin's lists wrap platform-specific rules in `!#if` blocks, which the
engine would read as comments. `FilterListText` resolves them for the platform
before the engine sees them: Safari's conditions for WebKit, plus `env_mobile`
on iPhone and iPad, and Chromium's for Chromium.

Until the first list arrives, Ohm's own baseline rules block third-party
loads from well-known advertising and analytics hosts, and they stay beside the
lists afterwards. Whenever a new filter is in force, after a list arrived,
updated or was turned on, the core says so (`CosmeticFiltersChanged`) and every
open document asks again, so it hides what the new list names without loading
again.

YouTube, on its full site and its phone one, needs rules of Ohm's own. It holds
the stream of a video back for several seconds when it was asked for with ads
that then never play. uBlock Origin's lists notice the stall and load the video
again another way, so each one starts late. Ohm's baseline asks for every video
that other way from the start, as YouTube's own previews do. A watch page
already holds the answer for its first video, asked for with ads by YouTube's
server, so a rule edits the script that starts the player to give it the
video's ID and start time instead, and the player asks for itself: at once on
the full site, which plays by itself, and as a video to tap on the phone site,
which would otherwise start it without sound. An answer
asked for without ads, or for a video that can't play, stays as it is.

## Blocking and sites

Blocking holds for every Space alike and is on or off (`SetContentBlocking`).
Off blocks nothing and leaves the lists as they are. A device that never chose
starts off only if every persistent Space had blocking off, from when each
Space chose for itself; that first answer is kept, and announced when the
persistent session opens. Spaces still carry their old `ContentBlockingPolicy`,
so older builds read their sessions, but it no longer decides anything. A store
an earlier build kept at its Strict level reads as the lists that level turned
on.

A page's actions turn blocking off, or on again, for the site it shows, in every
Space (`SetSiteContentBlocking`). The device store keeps a site turned off from
a persistent Space, even one a private Space turned off first; one turned off
from any other Space, such as a private one, lasts as long as the process and
goes with that Space. Turning a site on again removes it however it was kept,
from any Space. `ContentBlockingApplies` answers whether a page blocks on a
site, whichever Space it is in, one the core does not know included, as while
sync replaces a Space.

Settings has a page of its own for all of it: the switch for blocking and one
for each kind, then, one step in, every list by category with what there is to
know about it, My Filters, and the sites with blocking off, with how often the
lists update, Update Now and the backup.

## WebKit

WebKit has no per-request callback, so the core converts the lists into WebKit
content rules on a worker, never under its lock, and announces the result as a
`ContentRuleListSet`. WebKit evaluates each compiled list on its own, so an
exception in one list never reaches a rule in another: the core converts every
list that is on together and splits the rules into lists of at most 70,000,
well under WebKit's 150,000, with every exception repeated at the end of each.
Each list's identifier changes with its rules, so a rule-list store compiles
it once and keeps it across launches; the core answers the source of one the
store lacks (`ContentRuleListSource`), and the lists Ohm compiled earlier are
removed when no set names them. The set before the current one is kept, its
converted rules in the core and its compiled lists in the store for the rest of
the launch, so switching back, as when a list is turned off and on again, applies at once.
WebKit's store compiles on the main thread and parses a whole list first, so a
set it has never seen still costs that parse once. WebKit refuses a whole list
for one rule it can't read, so a refused list compiles again without the rules at
fault (`BrowserContentRuleListCompilerAdapter`), and one that can't compile at all
costs only itself. Each set the core announces compiles as it comes, whether or
not a window is open.

The first web page a launch shows, restored pages and links that open the app
included, waits for the rules before it loads (`WebKitContentRules.settle`). They
are usually compiled already, and the wait is too short to notice. When they are
not, as on a first launch or after an update changes the converter, pages wait 2
seconds at most in all, once a launch, and rules that cannot be compiled end the
wait at once; a page that loaded without them reloads once they arrive. The
window itself never waits. When the lists changed since they were last converted,
the rules converted last hold until the new ones are ready.

Each page owns its user content controller. A main-frame navigation installs
or removes Ohm's lists for the site it goes to before the page loads it, so a
site's switch costs no compilation. A list update takes effect on each page's
next navigation; the page whose site the person switched reloads. The lists
carry the rules that block loads, and the person's own hiding rules, which
the element picker writes. The filter lists' hiding, the sites' own included, is
left to the cosmetic bridge below: in a list, a site's hiding rule matches every
address and is weighed on every load a page makes, which slowed pages that load
as they go several times over. The person's few rules stay, because WebKit
applies them before a page first renders, in a sheet the page can neither
reach nor outrank. A main-frame navigation also installs the site's scriptlets
(`PageScriptlets`) at document start, in place of the previous site's
(`BrowserPageScriptletSession`): one user script in the page's own world, and
one in a world of Ohm's own for the scriptlets uBlock Origin keeps away from
the page. A frame's navigation adds its host's the same way, for the frames of
that host alone, while the page's own site still decides whether Ohm blocks.
WebKit cannot replace a response, so a redirect filter is left out and its
request allowed. An isolated launch compiles into a store of its own under the
temporary folder, or in the caches folder for a named isolated profile, which
keeps it between launches.

## Chromium

Chromium checks each request itself, so its pages use the engine filter
directly rather than converted rules. The core compiles every list that is on,
resolved for Chromium's conditions (`env_chromium`), into one filter on a
worker, saves it beside the lists so the next launch only loads it, and puts it
in a `ContentFilterSlot`. A saved filter that doesn't read is compiled again, and
one that can't be saved, as on a full disk, applies from memory. The engine binding finds the slot once, through
`ohm_app_content_filter_slot`, and checks each request with
`ohm_content_filter_slot_check` on a sequence of its own: the check takes no
core lock and runs no managed code, and a check under way when the filter is
replaced finishes with the one it began with.

The host's `content-filter.patch` puts a filtering URL loader factory in front of
each Ohm page's document and frame-navigation factories, and those of its
workers. A page with a service worker hands its requests to the worker, whose
own the page's factory never sees, so a shared or service worker's are checked
as its site's are. The page's WebSockets are checked as they connect. A request
the filter blocks fails with `ERR_BLOCKED_BY_CLIENT`; a top-level document is
never blocked, nor is a service worker's own script. Each redirect a request it allowed is about to follow is checked the
same way, as the request it becomes. The filter judges every request as part
of the top-level page, as Brave does: a filter's `$domain` and `$third-party`
options and the site's own rules are about the page the tab shows, not the
frame that asks. Whether a page blocks at all is the core's answer at each main-frame
commit (`PageBlocksContent`), the same as `ContentBlockingApplies`, so a site's
switch takes effect when the page reloads, in the workers that outlive the
reload too, and a list update at once.

A request a redirect filter matches is answered by the binding itself with the
resource the filter names, such as an empty script or a transparent image, so
a page that expects the script still runs; a frame is never redirected. Before
each commit, a frame's as well as the page's, the binding asks the core for the
document's scriptlets (`PageInjectedScript`), which the page's own site decides
whether to run, and hands them to the committing frame through Chromium's
`js_injection` component, which the patch wires into the renderer: the frame
runs them as the document starts, before its own scripts, some in the page's own
world and the rest in an isolated world that is neither the bridges' nor an
agent's. uBlock Origin's scriptlets share a `scriptletGlobals` object, which
the core declares around them on both engines.

Both engines count what they stop for the shield. WebKit tells the page of each
load a rule blocks. Chromium's filter counts requests by host for the document
they belong to, and the binding presents them (`RequestsBlocked`) a few times a
second at most, starting afresh with each new document. The Mac hands both to the core
(`RecordBlockedRequests`), which counts them for the page by registrable domain
and publishes the count (`PageBlockingChanged`).

The core also keeps what the Mac's Privacy Report shows (`GetPrivacyReport`):
for each profile and day of the last 30, how many requests to each tracker's
domain were blocked on each website's domain, in the device store
(`PrivacyReportLedger`). It never holds an address, never syncs, and records
nothing for a private window. Since it names the websites visited, it goes with
the history: clearing history, a Space's retention, removing a site's last
address and deleting a Space take it along. A range that starts within a day
clears that whole day.

Element hiding on Chromium pages goes through the cosmetic bridge below, since
Chromium applies no hiding rules of its own.

## Cosmetic filtering

Blocking a request can leave the box it would have filled, so a page shows
empty space where an ad was. Ohm's cosmetic bridge
(`BrowserCosmeticFilterContentBridge`) closes those boxes on both engines, as
ad blockers such as uBlock Origin do. It runs in every document, in Ohm's
own content world, and asks the core (`DocumentCosmetics`), which answers from
its compiled filter for the page's Space and the site it shows:

- As the document starts: the site's hiding rules, and its procedural
  filters, which plain CSS cannot express, such as `:has-text()`, `:upward()`,
  `:matches-css()` and the `:remove()` and `:style()` actions. A filter that only
  restyles what a plain selector matches is a style rule beside the hiding
  ones. The bridge
  applies them and applies them again as the document changes.
- As elements appear: the generic hiding rules for the classes and ids they
  show, and whether the frames, images and objects they load are ones the
  filter blocks; those elements collapse.

The bridge stays out of the page's own work, and keeps hiding for as long as
the document lives:
- **When it starts:** it watches what appears only once the first answer
  says the page blocks. The first ask goes again if no answer comes, a couple
  of times at most.
- **The observer only queues:** the elements it queues are looked at while
  the page is idle, a few milliseconds at a time. Each subtree's elements are
  listed once and looked at a slice at a time, and an element the page removed
  meanwhile is passed over.
- **What can't wait:** two things are done in the observer callback itself:
  - a collapsed slot that content fills shows again;
  - on WebKit, the bridge's sheet goes back if the page took it away.
- **No idle callbacks:** where an engine has none, the work runs just after
  the next frame, never in a frame callback. A frame's document runs its frame
  callbacks after the top document's, in the middle of that frame. A hidden
  page is looked at on a timer.
- **Asks:** in a page's first second they go out at once, so what it opens
  with is hidden before it is seen. Later they gather briefly, so a new ad is usually
  hidden within a few tenths of a second.
- **On a quiet page:** a page that keeps asking about new names without
  anything to hide, for over a minute, is looked at less often and its asks
  gather longer.
  - **What still counts:** the survey still looks at everything, and the
    procedural filters still run again.
  - **Back to the normal pace:** anything hidden, or the page moving to
    another entry of its own history.
- **The empty-slot sweep** (below) runs in every document that blocks. It
  reads layout, so it runs a while after the change that prompted it: while the
  page is idle, or just after the next frame where the engine has no idle
  callbacks.
- **Odd elements:** an element the page made odd enough to throw, such as a
  form whose inputs are named after its own properties, is passed over. So is a
  filter that can't run.
- **On a busy page:** a page that changes faster than the observer should record,
  as Reddit does while it loads, is looked at whole after a rest. The rest grows
  while the page keeps on, unless its changes bring things to hide. Meanwhile the
  bridge still puts its sheet back and runs the procedural filters.
- **As the page moves:** an answer reaches its document though the page's address
  changed within the site meanwhile. A document that comes back from the
  back-forward cache, or whose site blocks again, asks afresh.

The hiding rules, the site's and the generic ones alike, go where the page's
scripts cannot reach them where the engine allows it:

- On Chromium, each frame's renderer gives Ohm's content world alone
  `__ohmUserSheet.insert(css)` (`chrome/renderer/ohm/ohm_user_sheet.cc`,
  wired by `content-filter.patch`), which adds the rules to the document as a
  user style sheet, as extensions' injected CSS is. The page can't list or read
  such a sheet, so it can't learn which rules matched the site, the person's
  own included, and user `!important` rules win over the page's, inline styles
  included. The bridge parses each rule on its own first and passes the
  browser's own rewrite of it, so a malformed rule can't swallow the next.
- WebKit has no user style sheet a page can't reach. There the rules go into
  one sheet the bridge adopts, which it puts back as the document changes if the
  page removes it, turns it off or deletes its rules. Only the person's own
  rules also go into WebKit's content rules (see WebKit above).
- **On the Mac,** the bridge answers WebKit pages from the filter compiled with
  Chromium's conditions, which Chromium's pages check requests against. So a
  list's hiding rule inside `!#if env_safari` doesn't apply on Mac WebKit pages.
  iPhone and iPad compile theirs with Safari's.

The filter lists' hiding comes from the bridge on both engines: the sites'
rules from its first answer, and the generic rules as elements appear. An
answer takes a frame or more, so the script that runs a document's isolated
scriptlets also hides, from the document's start, what the lists hide on that
site alone, in a sheet it takes back once the page has loaded and the bridge's
own holds the same rules. WebKit's
content rules would apply the generic ones before a page first renders, and
sites that check whether a bait element was hidden at once take that for
blocking and interrupt the page. An ad slot left with nothing to show also collapses: an
element named as one (`ad`, `advert`, `billboard`, `leaderboard`, `dfp` and the
like) or holding only an ad label such as "Advertisement", that shows no text,
image, video, frame or control, no image still to load and no background
image. A collapsed slot shows again when something it may show arrives inside
it, and the next sweep looks at it afresh, a few times at most. Ohm's
baseline also hides a JW Player video while it floats over the page.

A page on a site where Ohm does not block gets nothing, and the bridge
stops. The compiled filter is built on every platform for this: with
Chromium's `!#if` conditions on the Mac, where Chromium also checks requests
against it, and with Safari's on iPhone and iPad.

## Hiding an element

Hide Elements, in the page menu, the page's context menu and the Ad Blocker
popover on the Mac, and in the address field on iPhone and iPad, starts the bridge's element picker in the page's top document. It lays a
pane over the page that takes the person's input, so nothing in the page, a
frame included, selects text, drags or follows a link meanwhile.

- **A click** hides the item under the pointer at once. The picker outlines it
  first, as the pointer passes over it.
- **A drag** away from where the press began takes in the blocks around the
  item, one after the other, and dragging back lets them go; letting go of the
  button hides what is outlined. A block no bigger than the one inside it is
  passed over. On a touch screen a finger that holds still drags, and one that
  moves sooner scrolls.
- **The page itself is never taken in:** neither a click nor a drag picks the
  page's main part or what holds it, most of the window, or, for a drag, most of
  the page's words. What floats over the page, as a pop-up does, may cover it.
- **Escape** takes a drag back to the item it began on, then lets it go, and
  otherwise stops the picker.
- **Undo and Redo** take each hide back and make it again, the rule with it.
  Cancel takes back every hide since the picker started; Done keeps them.

What is hidden dissolves, and the core adds it to My Filters as a rule for the
page's host (`BlockElement`), so it applies from then on, on both engines, like
any filter the person wrote; undoing it removes that rule alone
(`UnblockElement`). My Filters is the only place it is kept. The picker writes
the shortest selector that matches the element alone, by its names where they
are unique and otherwise by its place in the page, and hides nothing it cannot
single out. Only the person's own input picks: events the page makes up pass
through. The core refuses a selector that could be more than a hiding rule for
that host: one with a control character or line separator, one a list reads as a
scriptlet or an HTML filter, another rule's separator, or one over 1 KB; what it
refused shows again. The app's own bar (`BrowserElementPickerBar`) shows the
buttons. The picker ends when its document goes, into the back-forward cache, to
another history entry, or when the page navigates.

The Mac's Ad Blocker popover lists what is hidden on the site (`BlockedElements`)
and shows any of it again, one by one or all at once, as Safari's Show Hidden
Items does (`BrowserBlockedElements`). The bridge names each by the words it
shows or the kind of thing it is, read from the open document and kept nowhere.
What was hidden since the document loaded shows at once. What the document
loaded already hidden shows once the core's rules without it are in force and
the page loads again. Show Hidden Elements, offered where the page's host has
such rules (`PageBlocksElements`), does the same for all of them.
