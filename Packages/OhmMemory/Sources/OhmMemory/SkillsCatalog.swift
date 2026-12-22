import Foundation

public struct SiteSkillSummary: Sendable, Equatable, Codable {
    public let name: String
    public let domain: String
    public let summary: String

    public init(name: String, domain: String, summary: String) {
        self.name = name
        self.domain = domain
        self.summary = summary
    }
}

public struct SiteSkill: Sendable, Equatable, Codable {
    public let name: String
    public let domain: String
    public let summary: String
    public let markdown: String

    public init(name: String, domain: String, summary: String, markdown: String) {
        self.name = name
        self.domain = domain
        self.summary = summary
        self.markdown = markdown
    }
}

/// Pure-Markdown built-in Site Skills catalog. Contains zero executable code.
public enum SkillsCatalog {
    public static func list() -> [SiteSkillSummary] {
        allSkills.map { SiteSkillSummary(name: $0.name, domain: $0.domain, summary: $0.summary) }
    }

    public static func show(name: String) -> SiteSkill? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allSkills.first { $0.name == key }
    }

    /// The Ohm skill as the `SKILL.md` a coding agent loads from its own skills folder. Catalog skills carry no front
    /// matter, because Ohm routes those itself.
    public static var agentSkillFile: String {
        """
        ---
        name: ohm
        description: Browse and automate web pages in the user's running Ohm browser, and use other Mac apps, with the `ohm` command. Use for signed-in sites, reading several pages at once, or filling forms.
        ---

        \(show(name: "ohm")?.markdown ?? "")

        """
    }

    /// Returns the skill whose domain or alias equals `host` or is a dot-bounded suffix of it; the longest domain wins.
    public static func matching(host: String?) -> SiteSkill? {
        guard
            let host = host?.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
                .lowercased(),
            !host.isEmpty
        else {
            return nil
        }
        return
            domainIndex
            .filter { host == $0.domain || host.hasSuffix("." + $0.domain) }
            .max { $0.domain.count < $1.domain.count }?.skill
    }

    /// Every domain the matching skill covers (its own domain plus aliases), so a note saved for `x.com` also routes
    /// on `twitter.com`. Empty when no skill matches.
    public static func aliasDomains(forHost host: String?) -> [String] {
        guard let skill = matching(host: host) else { return [] }
        return [skill.domain] + (aliases[skill.name] ?? [])
    }

    /// Extra domains that share a skill's layout. Amazon and Google Search list exact `www.` hosts so AWS,
    /// Drive, Maps, and Cloud never inherit a storefront or search playbook.
    private static let aliases: [String: [String]] = [
        "youtube": ["youtu.be"],
        "notion": ["notion.site", "notion.com"],
        "ietf": ["rfc-editor.org"],
        "x": ["twitter.com"],
        "amazon": [
            "www.amazon.co.uk", "www.amazon.ca", "www.amazon.de", "www.amazon.fr", "www.amazon.co.jp", "www.amazon.in",
        ],
        "stackoverflow": [
            "stackexchange.com", "superuser.com", "serverfault.com", "askubuntu.com", "mathoverflow.net",
        ],
        "hugging-face": ["hf.co"],
        "crates": ["docs.rs"],
    ]

    private static let domainIndex: [(domain: String, skill: SiteSkill)] = allSkills.flatMap { skill in
        ([skill.domain] + (aliases[skill.name] ?? [])).map { (domain: $0, skill: skill) }
    }

    private static let allSkills: [SiteSkill] = [
        SiteSkill(
            name: "youtube",
            domain: "youtube.com",
            summary: "Read video titles, chapters, transcripts, and clean watch URLs.",
            markdown: """
                # Skill: YouTube (`youtube.com`)
                - `browser_read` a watch page for title, channel, description links, and chapters; `hidden: true` includes the folded description.
                - What is said: `browser_transcript` first. If it hands out no text, open a `browser_copy` of the video, and in the copy click the description's `...more`, then `Show transcript`, then `browser_read` it there. The person's own tab keeps playing untouched.
                - Keep `v` and `t` query parameters; strip `si`, `pp`, and `feature`.
                - Never Subscribe, Like, or comment without user intent.
                """
        ),
        SiteSkill(
            name: "github",
            domain: "github.com",
            summary: "Inspect PR diffs, issues, commits API, CI checks, and repository files cleanly.",
            markdown: """
                # Skill: GitHub (`github.com`)
                - `browser_read` READMEs, issues, and PR conversations; it starts at a `#fragment` such as a README heading or `#L10-L40`.
                - PR tabs: `/pull/<n>/commits`, `/checks`, `/files`; append `.diff` or `.patch` to a PR or commit URL for a compact raw diff.
                - Commit history API (avoids HTML 429 rate-limits): `https://api.github.com/repos/<owner>/<repo>/commits?author=<user>`.
                - Issues query: `/issues?q=is:issue+label:<name>+sort:created-asc`; `/releases/latest` skips pre-releases while `/tags` lists all tags.
                - Raw files: `raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>`; code search: `/search?q=<terms>+repo:<owner>/<repo>&type=code`.
                - Require explicit approval before Merge, Approve, Close, or posting comments.
                """
        ),
        SiteSkill(
            name: "gmail",
            domain: "mail.google.com",
            summary: "Triage threads, read messages, and guard Send/Delete behind approval.",
            markdown: """
                # Skill: Gmail (`mail.google.com`)
                - Search by URL in a `browser_copy`: `#search/<encoded query>` with operators (`from:`, `is:unread`, `newer_than:2d`, `has:attachment`).
                - Inbox rows are `role="row"` refs; to read a message, open its row in a `browser_copy`, then `browser_read` for sender, time, and body. Opening one marks it read.
                - Never Send, Archive All, or Delete Permanently without explicit approval.
                - Never store email addresses or message contents in memory automatically.
                """
        ),
        SiteSkill(
            name: "slack",
            domain: "app.slack.com",
            summary: "Read channels and threads using accessibility refs; gate message sends.",
            markdown: """
                # Skill: Slack (`app.slack.com`)
                - Channels and DMs are `treeitem` refs in the sidebar; `browser_read` gives clean message text from the virtualized list.
                - Search older messages in a `browser_copy`, with modifiers (`in:#channel`, `from:@name`, `after:2026-01-01`, `has:link`).
                - Require explicit approval before posting or sending DMs.
                """
        ),
        SiteSkill(
            name: "notion",
            domain: "notion.so",
            summary: "Read pages, toggles, and database views; wait for async hydration.",
            markdown: """
                # Skill: Notion (`notion.so`, `notion.site`)
                - Blocks hydrate after load: snapshot or retry `browser_read` if content is still loading.
                - Collapsed toggles load their children when expanded; expand the needed toggle refs in a `browser_copy`.
                - Databases are virtualized: in a `browser_copy`, use a view's filters rather than scrolling for rows. Changing a shared view changes it for everyone, so don't save it.
                - Gate edits, sharing, and comments behind user intent.
                """
        ),
        SiteSkill(
            name: "linear",
            domain: "linear.app",
            summary: "Open issues by identifier and read status, description, and comments.",
            markdown: """
                # Skill: Linear (`linear.app`)
                - Open issues directly at `linear.app/<workspace>/issue/<TEAM-123>` instead of scrolling boards.
                - `browser_read` an issue for identifier, title, status, assignee, description, and comments.
                - Filter lists with the Filter menu refs in a `browser_copy`.
                - Gate status, assignee, and comment changes behind user intent.
                """
        ),
        SiteSkill(
            name: "google-docs",
            domain: "docs.google.com",
            summary: "Read Docs text via the HTML view; gate sharing and edits.",
            markdown: """
                # Skill: Google Docs (`docs.google.com`)
                - The editor body is canvas-rendered; for text, `browser_copy` the URL `/document/d/<id>/mobilebasic` and `browser_read` it.
                - Comments and the outline are refs in `browser_snapshot`; spreadsheets under `/spreadsheets/` follow the google-sheets skill.
                - Gate Share, Resolve, and document edits behind explicit approval.
                """
        ),
        SiteSkill(
            name: "google-sheets",
            domain: "sheets.google.com",
            summary: "Read ranges via the HTML view, Name Box, and formula bar.",
            markdown: """
                # Skill: Google Sheets (`docs.google.com/spreadsheets`)
                - Cells are canvas-rendered; for values, `browser_copy` the URL `/spreadsheets/d/<id>/htmlview` and `browser_read` the table.
                - For a formula, type its cell in the Name Box of a `browser_copy` and read the formula bar.
                - Require explicit approval before bulk edits, imports, or sharing changes.
                """
        ),
        SiteSkill(
            name: "google-search",
            domain: "www.google.com",
            summary: "Extract organic results without ads or AI overview noise.",
            markdown: """
                # Skill: Google Search (`www.google.com`)
                - Search by URL: `/search?q=<encoded>&udm=14` returns plain web results without AI overview or widgets.
                - `browser_read` for result titles, snippets, and destination URLs; skip `Sponsored` results.
                - Open several results at once with `browser_open(urls: [...])`.
                """
        ),
        SiteSkill(
            name: "linkedin",
            domain: "linkedin.com",
            summary: "Read profiles, job listings, and messaging threads with rate-limit care.",
            markdown: """
                # Skill: LinkedIn (`linkedin.com`)
                - `browser_read` profiles, job descriptions, and posts before scrolling the feed.
                - Scope snapshots with `selector` or `ref` to skip feed sidebars.
                - Gate Connect, Follow, messages, and Easy Apply behind explicit approval.
                """
        ),
        SiteSkill(
            name: "calendar",
            domain: "calendar.google.com",
            summary: "Inspect schedule views, event details, and attendee availability.",
            markdown: """
                # Skill: Google Calendar (`calendar.google.com`)
                - Look up another date by URL in a `browser_copy`: `/calendar/r/day/2026/3/14` (or `week`, `month`).
                - Click an event chip in a `browser_copy`; the returned snapshot shows its dialog with time, location, and guests.
                - Require explicit approval before creating, changing, or canceling events or invites.
                """
        ),
        SiteSkill(
            name: "x",
            domain: "x.com",
            summary: "Extract posts and full threads from status pages without posting or engaging.",
            markdown: """
                # Skill: X / Twitter (`x.com`)
                - Threads: `browser_read` the `/status/<id>` page; the author's consecutive self-replies under the focal post are the thread.
                - Posts are `article[data-testid="tweet"]`, text `[data-testid="tweetText"]`, time `time[datetime]`.
                - Timelines are virtualized: scroll a `browser_copy` in steps and dedupe by status ID.
                - Strip `s`, `t`, and `ref_src`. Logged-out views truncate replies; say so instead of guessing.
                - Never Post, Reply, Repost, Like, Follow, or DM without explicit user intent.
                """
        ),
        SiteSkill(
            name: "reddit",
            domain: "reddit.com",
            summary: "Read posts and full comment trees via old.reddit or JSON views; sort by URL.",
            markdown: """
                # Skill: Reddit (`reddit.com`)
                - Prefer `old.reddit.com` (same path) for static HTML and full comment trees.
                - Append `.json` to a post or listing URL for structured title, score, and comments.
                - New Reddit nests `shreddit-comment` elements by `depth`; expand `more replies` refs in a `browser_copy` before reading whole threads.
                - Sort by URL (`?sort=top&t=week`) instead of menus.
                - Never vote, post, comment, join, or message without explicit user intent.
                """
        ),
        SiteSkill(
            name: "amazon",
            domain: "www.amazon.com",
            summary: "Compare products across tabs by ASIN, real price, rating, and seller; gate checkout.",
            markdown: """
                # Skill: Amazon (`amazon.com`)
                - Compare with one `browser_open(urls: [...])`, then `browser_read` each tab for title, price, rating, reviews, and seller.
                - Clean URLs to `/dp/<ASIN>`; drop `ref=`, `th`, `psc`, `tag`, and tracking parameters.
                - Price is `.a-price .a-offscreen`; ignore struck-through list prices and check `Ships from` / `Sold by`.
                - Search rows are `[data-component-type="s-search-result"]` with `data-asin`; skip `Sponsored` rows unless asked.
                - Never Buy Now, Place your order, Add to Cart, or Subscribe & Save without explicit approval.
                """
        ),
        SiteSkill(
            name: "wikipedia",
            domain: "wikipedia.org",
            summary: "Read article sections and structured infobox facts with citations stripped.",
            markdown: """
                # Skill: Wikipedia (`wikipedia.org`)
                - Facts: `browser_snapshot(selector: "table.infobox")`; a section: `browser_read` the `#Section_name` URL.
                - Short summary JSON: `/api/rest_v1/page/summary/<Title>` on the same language host.
                - Strip footnote markers (`[12]`), name the source section, and check `Last edited` before calling a fact current.
                - Never edit articles or talk pages.
                """
        ),
        SiteSkill(
            name: "stackoverflow",
            domain: "stackoverflow.com",
            summary: "Find accepted and top-voted answers, check freshness, and search with operators.",
            markdown: """
                # Skill: Stack Overflow (`stackoverflow.com`, Stack Exchange)
                - `browser_read` a question for the question then answers; accepted is `.accepted-answer`, each `.answer` has `data-score`.
                - Sort with `?answertab=score`; search `/search?q=[swift] is:answer score:5`.
                - Check answer dates and comments for outdated notes before applying code.
                - Never vote, answer, comment, or edit without explicit user intent.
                """
        ),
        SiteSkill(
            name: "hacker-news",
            domain: "news.ycombinator.com",
            summary: "Read front-page stories, comment threads, and search without voting or posting.",
            markdown: """
                # Skill: Hacker News (`news.ycombinator.com`)
                - Stories link to `item?id=` (comments), `user?id=` (author), and `from?site=`; `?p=2` pages lists.
                - `browser_read` an `item?id=` page for the thread; nesting is indentation only, so keep reply order.
                - Search: `hn.algolia.com/?q=<terms>&sort=byDate`.
                - Never upvote, flag, hide, submit, or reply without explicit user intent.
                """
        ),
        SiteSkill(
            name: "arxiv",
            domain: "arxiv.org",
            summary: "Read abstracts, HTML full text, and run exact date-range or journal_ref searches.",
            markdown: """
                # Skill: arXiv (`arxiv.org`)
                - Normalize links to `/abs/<id>` and `browser_read`: title, authors, abstract, versions (`v1`, `v2`). Prefer `/html/<id>` over `/pdf/<id>` for full text.
                - New papers: `/list/<category>/new` (`cs.LG`); basic search: `/search/?query=<terms>&searchtype=all` (or `searchtype=journal_ref` for journal refs).
                - Advanced search: `/search/advanced?terms-0-operator=AND&terms-0-term=<q>&terms-0-field=journal_ref&date-filter_by=date_range&date-from_date=2023-10-01&date-to_date=2023-11-01&date-date_type=announced_date_first`.
                - Announced `date-to_date` is exclusive: for all of Oct 2023 use `2023-10-01` to `2023-11-01` (not `10-31`, which returns 0 results).
                - Cite `arXiv:<id>` with version; flag preprints as not peer reviewed.
                """
        ),
        SiteSkill(
            name: "apple-developer",
            domain: "developer.apple.com",
            summary: "Read Apple API docs, availability, and WWDC session transcripts.",
            markdown: """
                # Skill: Apple Developer (`developer.apple.com`)
                - Symbols are `/documentation/<framework>/<symbol>`, rendered client-side: snapshot or retry `browser_read` once hydrated.
                - Report availability badges (e.g. `iOS 26.0+`), any Deprecated banner, and the declaration in the requested language.
                - Search `/search/?q=<terms>`; WWDC sessions are `/videos/play/wwdc<year>/<id>` with a readable Transcript.
                - Never sign in, download profiles, or change account settings without explicit user intent.
                """
        ),
        SiteSkill(
            name: "mdn",
            domain: "developer.mozilla.org",
            summary: "Read MDN reference pages, Baseline status, and browser compatibility tables.",
            markdown: """
                # Skill: MDN (`developer.mozilla.org`)
                - Pages are `/en-US/docs/Web/<API|CSS|HTML|JavaScript>/...`; search `/en-US/search?q=<terms>`.
                - `browser_read` gives syntax, parameters, and examples; quote the Baseline badge and any Experimental or Deprecated banner.
                - Compatibility renders client-side: `browser_read` the `#browser_compatibility` URL after it settles instead of guessing versions.
                """
        ),
        SiteSkill(
            name: "ietf",
            domain: "ietf.org",
            summary: "Jump to RFC sections by number instead of reading whole specs.",
            markdown: """
                # Skill: IETF RFCs (`datatracker.ietf.org`, `rfc-editor.org`)
                - RFCs exceed one read: read on with `offset`, or `browser_copy` the URL `<rfc url>#section-15.5.19`, whose read starts at that section.
                - Section numbers and titles: `browser_snapshot(selector: "#toc")`.
                - Quote section number and title verbatim; check `Obsoletes` / `Updated by` before calling text current.
                """
        ),
        SiteSkill(
            name: "substack",
            domain: "substack.com",
            summary: "Read Substack posts and archives; flag paywalled truncation.",
            markdown: """
                # Skill: Substack (`*.substack.com`)
                - Posts are `/p/<slug>` (comments at `/p/<slug>/comments`); list posts with `/archive?sort=new`.
                - Strip `utm_*`, `r`, and `triedRedirect` from shared links.
                - Paid posts stop at a subscribe wall: summarize only the visible part and say it is truncated.
                - Never subscribe, pledge, like, or comment without explicit user intent.
                """
        ),
        SiteSkill(
            name: "stripe-docs",
            domain: "docs.stripe.com",
            summary: "Read Stripe API reference fields and guides from the open page; never copy keys.",
            markdown: """
                # Skill: Stripe Docs (`docs.stripe.com`)
                - `browser_read` the open page first: API reference attributes list type, description, and enum values (e.g. `status`).
                - Stay on the open tab when it has the answer: navigating to `/pay...` paths (`/api/payment_intents`) waits for user approval.
                - Guides have a plain-Markdown twin (append `.md`); open it only when the rendered page is truncated.
                - API reference: `/api/<resource>/<action>` (e.g. `/api/customers/create`); note the API version shown.
                - Pick the code sample language with the selector refs instead of reading every tab.
                - Signed-in samples embed the user's test keys: never copy keys into answers or memory.
                """
        ),
        SiteSkill(
            name: "hugging-face",
            domain: "huggingface.co",
            summary: "Read model/dataset cards, exact license filters, and dataset-server rows via JSON.",
            markdown: """
                # Skill: Hugging Face (`huggingface.co`)
                - Repos: `/<org>/<model>`, `/datasets/<org>/<name>`, `/spaces/<org>/<name>`; files at `/tree/main`, raw at `/raw/main/<path>`.
                - Metadata JSON: `/api/models/<org>/<model>` (or `/api/datasets/...`) for tags, downloads, license, and files.
                - Search with exact filter syntax: `/models?search=<terms>&license=license:apache-2.0&sort=downloads` (use `license=license:<id>`, not `license=<id>` which is silently ignored).
                - JS dataset viewer rows: `https://datasets-server.huggingface.co/first-rows?dataset=<id>&config=default&split=train`.
                - Report license and gating; never accept gated terms, create tokens, or like without explicit user intent.
                """
        ),
        SiteSkill(
            name: "npm",
            domain: "npmjs.com",
            summary: "Read npm package version, weekly downloads, license, and deprecation from the page sidebar.",
            markdown: """
                # Skill: npm (`npmjs.com`)
                - `browser_read` a package page (`/package/<name>`, scoped `/package/@scope/name`): its Package Sidebar lists Install, Weekly Downloads, Version, License, and Last publish.
                - Tabs via `?activeTab=versions|dependencies|dependents`; `registry.npmjs.org/<name>/latest` JSON has dependencies and repository.
                - Report weekly downloads, last publish date, and any deprecation banner before recommending a package.
                """
        ),
        SiteSkill(
            name: "pypi",
            domain: "pypi.org",
            summary: "Check PyPI releases, Python requirements, and yanked versions via JSON.",
            markdown: """
                # Skill: PyPI (`pypi.org`)
                - Projects: `/project/<name>/`; a version: `/project/<name>/<version>/`; releases at `#history`.
                - Fast facts: `/pypi/<name>/json` gives `info.version`, `requires_python`, `requires_dist`, and `project_urls`.
                - Flag yanked releases and the `Requires: Python` constraint before recommending a version.
                """
        ),
        SiteSkill(
            name: "crates",
            domain: "crates.io",
            summary: "Check Rust crate versions and dependencies; read API docs on docs.rs.",
            markdown: """
                # Skill: crates.io (`crates.io`, `docs.rs`)
                - crates.io renders client-side; prefer `crates.io/api/v1/crates/<name>` JSON for max stable version, downloads, and repository.
                - Versions: `/crates/<name>/versions`; dependencies: `/crates/<name>/<version>/dependencies`.
                - API docs: `docs.rs/<crate>/latest/<crate_name>/`; search a crate's docs with `?search=<term>`.
                """
        ),
        SiteSkill(
            name: "wolfram-alpha",
            domain: "wolframalpha.com",
            summary: "Query Wolfram Alpha directly by URL and extract result pod alt text cleanly.",
            markdown: """
                # Skill: Wolfram Alpha (`wolframalpha.com`)
                - Open queries directly via `https://www.wolframalpha.com/input?i=<url-encoded-query>` instead of typing in the homepage search box.
                - Wait for result pods to render, then call `browser_read` — pod answers render in `<img alt>` values that `browser_read` extracts directly.
                - Pod buttons (`More`, `Exact form`, `Approximate form`) change the page, so click them in a `browser_copy`.
                """
        ),
        SiteSkill(
            name: "cambridge-dictionary",
            domain: "dictionary.cambridge.org",
            summary: "Open direct word entries on Cambridge Dictionary to skip search-form interstitials.",
            markdown: """
                # Skill: Cambridge Dictionary (`dictionary.cambridge.org`)
                - Navigate directly to `https://dictionary.cambridge.org/dictionary/english/<word>` (lowercase hyphenated, e.g. `ice-cream`) to avoid search-form bot interstitials.
                - `browser_read` the entry page for part of speech, IPA pronunciation, definitions, idioms, and examples.
                - For bilingual entries use `/dictionary/<lang1>-<lang2>/<word>` (e.g. `english-spanish`) only when asked.
                """
        ),
        SiteSkill(
            name: "ohm",
            domain: "ohm.local",
            summary:
                "Drive live Ohm browser tabs, snapshots, actions, REPL, screenshots, linked Macs, and Mac apps from the `ohm` CLI.",
            markdown: """
                # Skill: Ohm Browser (`ohm`)
                Drive live Ohm tabs (auto-discovers local socket; Private Spaces excluded):
                - Tabs: `ohm tabs [--json]`, `ohm open <url> [--background]`.
                - Act: `ohm snapshot [--tab <id>]`, then `ohm act <ref> click|fill|type|press|select|hover|scroll [text]`.
                - Visual & JS: `ohm screenshot [--out <path>]`, `ohm repl <js>`, `ohm browse script -e 'await withTab(url, p => p.text())'`.
                - Devices & Mac apps: `ohm devices`, `ohm computer tree|click --app <App>`.
                - Memory & skills: `ohm memory search <q>`, `ohm skills show <name>`.
                - Rich visuals in Ohm Ask: fenced `ohm-chart` JSON (`{"type":"line|bar|area|point","title":"...","data":[{"x":"...","y":1}]}`) for native charts, or self-contained `ohm-visual` static HTML/CSS/SVG (no JavaScript, external URLs, or servers).
                """
        ),
    ]
}
