import OhmCore
import SwiftUI

/// What a step's row can do beyond opening. What only one device offers is nil on the others.
struct OrbitAskStepActions {
    // MARK: - Variables

    /// The folder the turn worked in, which its files are named from.
    var folder: String?
    var work: (BrowserAskStep) async -> AgentStepWork? = { $0.work }
    /// Takes the person to the tab a step worked in, or to its page again.
    var openPage: (AgentStepWork.Page) -> Void = { _ in }
    var openLink: (URL) -> Void = { _ in }
    /// Shows a file in the Finder, on the Mac that has it, which no other device offers.
    var revealPath: ((String) -> Void)?
    /// Opens a delegated child thread when its summary row is clicked.
    var openThread: ((UUID) -> Void)?

    // MARK: - Actions

    /// `path` as short as it still says which file it is.
    func name(ofFile path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        if let folder, path.hasPrefix(folder + "/") { return String(path.dropFirst(folder.count + 1)) }
        return (path as NSString).lastPathComponent
    }
}

enum OrbitAskStepMetrics {
    // MARK: - Static Variables

    #if os(iOS)
        static let rowHeight: CGFloat = 32
        /// How far past a small button a finger still presses it.
        static let touchInset: CGFloat = -10
        static let handleHeight: CGFloat = 24
        static let codeSize: CGFloat = 12.5
        static let thoughtSize: CGFloat = 15
    #else
        static let rowHeight: CGFloat = 24
        static let touchInset: CGFloat = 0
        static let handleHeight: CGFloat = 13
        static let codeSize: CGFloat = 12
        static let thoughtSize: CGFloat = 13
    #endif
    static let rowSpacing: CGFloat = 4
    static let iconWidth: CGFloat = 20
    /// What a row inside a group stands in from it.
    static let indent: CGFloat = 16
    /// Quieter than the reply, and still easy to read.
    static let quiet = Color.primary.opacity(0.64)
    static let font = Font.orbitAsk(14, iOS: .subheadline)
}

struct OrbitAskChevron: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.orbitAsk(10, weight: .semibold, iOS: .caption2))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .accessibilityHidden(true)
    }
}

/// One line of the timeline: what it was, when, and whether it opens. A group, a step and a thought are all one.
struct OrbitAskStepRow<Icon: View>: View {
    // MARK: - Variables

    let label: String
    /// What the step did it to, such as a command, a file or a page.
    var object: String?
    var isCode = false
    /// Whether `label` says all of it, and `object` only where.
    var isAside = false
    /// The lines put into files and taken out of them.
    var lines: OrbitAskWorkSummary.Lines?
    /// A quiet word on how it ended, when that wasn't well.
    var ending: String?
    var time: Date?
    var duration: TimeInterval?
    var isActive = false
    /// Whether what it opens shows, or nil when it opens nothing.
    var isOpen: Bool?
    var press: (() -> Void)?
    @ViewBuilder let icon: Icon

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.orbitAskStepsAreNarrow) private var isNarrow

    // MARK: - Body

    var body: some View {
        Group {
            if let press { Button(action: press) { line }.buttonStyle(.plain) } else { line }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isOpen.map { Text($0 ? "Expanded" : "Collapsed") } ?? Text(verbatim: ""))
    }

    // MARK: - Actions - Subviews

    private var line: some View {
        HStack(spacing: 6) {
            icon
                .font(.orbitAsk(14, iOS: .subheadline))
                .foregroundStyle(OrbitAskStepMetrics.quiet)
                .frame(width: OrbitAskStepMetrics.iconWidth)
            if isActive {
                OrbitActivityShimmer(reduceMotion: reduceMotion) { words }
            } else {
                words.foregroundStyle(OrbitAskStepMetrics.quiet)
            }
            if let lines { OrbitAskLineCounts(lines: lines) }
            Spacer(minLength: 8)
            Group {
                if let ending { Text(verbatim: ending) }
                if let time, !isNarrow || isOpen == true {
                    Text(verbatim: time.formatted(date: .omitted, time: .shortened)).monospacedDigit().help(moment)
                }
            }
            .font(.orbitAsk(11.5, iOS: .caption))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .fixedSize()
            if let isOpen { OrbitAskChevron(isOpen: isOpen) }
        }
        .frame(minHeight: OrbitAskStepMetrics.rowHeight)
        .contentShape(Rectangle())
    }

    private var words: some View {
        HStack(spacing: 5) {
            Text(verbatim: label).lineLimit(1).layoutPriority(1)
            if let object {
                Text(verbatim: object)
                    .font(isCode ? .orbitAsk(12.5, design: .monospaced, iOS: .footnote) : OrbitAskStepMetrics.font)
                    .lineLimit(1)
                    .truncationMode(isCode ? .tail : .middle)
                    .opacity(isAside ? 0.7 : 1)
            }
        }
        .font(OrbitAskStepMetrics.font)
    }

    private var moment: String {
        let when = time?.formatted(date: .abbreviated, time: .standard) ?? ""
        guard let duration, duration >= 0.05 else { return when }
        let style = Duration.UnitsFormatStyle.units(
            allowed: [.hours, .minutes, .seconds], width: .abbreviated,
            fractionalPart: .show(length: duration < 10 ? 1 : 0))
        return "\(when) · \(Duration.seconds(duration).formatted(style))"
    }
}

extension OrbitAskStepRow where Icon == Image {
    init(
        symbol: String, label: String, lines: OrbitAskWorkSummary.Lines? = nil, time: Date? = nil, isOpen: Bool? = nil,
        press: (() -> Void)? = nil
    ) {
        self.init(label: label, lines: lines, time: time, isOpen: isOpen, press: press) { Image(systemName: symbol) }
    }
}

/// How many lines a change put in and took out.
struct OrbitAskLineCounts: View {
    let lines: OrbitAskWorkSummary.Lines

    var body: some View {
        HStack(spacing: 4) {
            if lines.added > 0 || lines.removed == 0 {
                Text(verbatim: "+\(lines.added.formatted())").foregroundStyle(Color(OrbitCodeText.added))
            }
            if lines.removed > 0 {
                Text(verbatim: "−\(lines.removed.formatted())").foregroundStyle(Color(OrbitCodeText.removed))
            }
        }
        .font(.orbitAsk(12, iOS: .caption))
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel("\(lines.added) lines added, \(lines.removed) removed")
    }
}

/// A thought: its first line, and all of it once opened.
struct OrbitAskThoughtView: View {
    // MARK: - Variables

    let id: String
    let text: String
    let toggle: (() -> Void) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var size = OrbitAskStepMetrics.thoughtSize
    @Environment(\.orbitAskQuoting) private var quoting
    @Environment(\.orbitAskSource) private var source
    @Environment(\.orbitAskPlaces) private var places

    private var isOpen: Bool { places?.isOpen(id, of: source?.turnID) == true }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            OrbitAskStepRow(
                symbol: "brain",
                label: isOpen ? String(localized: "Thought") : OrbitAskWorkSummary.thoughtLine(from: text),
                isOpen: isOpen
            ) {
                toggle { places?.toggle(id, of: source?.turnID) }
            }
            if isOpen {
                OrbitAskMarkdownView(text: text, fontSize: size, isMuted: true)
                    .padding(.leading, OrbitAskStepMetrics.iconWidth + 6)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }
        }
        .onChange(of: quoting?.leads(to: source) == true, initial: true) {
            if $1, let quote = quoting?.goal?.quote, Self.has(quote, in: text) {
                places?.setOpen(id, of: source?.turnID)
            }
        }
    }

    // MARK: - Actions

    /// Whether the thought `text` says what `quote` does, whatever Markdown is around the words.
    static func has(_ quote: ChatQuote, in text: String) -> Bool {
        text.filter(\.isLetter).contains(quote.text.filter(\.isLetter))
    }
}

/// One step: its row, and what it ran, changed or found once opened. A page is gone to instead.
struct OrbitAskStepView: View {
    // MARK: - Variables

    let step: BrowserAskStep
    let turn: BrowserAskTurn
    let actions: OrbitAskStepActions
    let toggle: (() -> Void) -> Void

    @Environment(\.orbitAskQuoting) private var quoting
    @Environment(\.orbitAskPlaces) private var places
    /// What a step from before Ohm was last opened did, once its file was read.
    @State private var read: AgentStepWork?

    private var isOpen: Bool { places?.isOpen(step.id, of: turn.id) == true }
    private var work: AgentStepWork? { step.work ?? read }
    /// The picture it looked at, where the file is.
    private var picture: String? { actions.revealPath == nil ? nil : step.picture }
    private var opens: Bool { step.hasWork || picture != nil }
    private var category: OrbitAskWorkSummary.Category {
        OrbitAskWorkSummary.category(for: step.toolName, kind: step.kind)
    }
    private var file: String? {
        guard category == .edit || category == .read else { return nil }
        return OrbitAskWorkSummary.scrubbedDetail(for: step)
    }

    /// What it was done to, unless the agent's own words say it.
    private var object: String? {
        if let page = step.page, category != .search {
            return page.title.flatMap { $0.isEmpty ? nil : $0 } ?? page.address.flatMap { URL(string: $0)?.host() }
        }
        guard OrbitAskWorkSummary.intent(of: step) == nil else { return nil }
        return file.map(actions.name(ofFile:)) ?? OrbitAskWorkSummary.scrubbedDetail(for: step)
    }

    private var ending: String? {
        if step.wasInterrupted == true { return String(localized: "Interrupted") }
        // Most of what fails, the agent works around, so it's said and never shouted.
        if let code = step.exitCode, code != 0 { return String(localized: "Exit \(code)") }
        return step.isError ? String(localized: "Failed") : nil
    }

    // MARK: - Body

    var body: some View {
        if let delegated = step.delegated {
            let statusText: String = {
                let base: String =
                    switch delegated.status {
                    case "done": String(localized: "Finished")
                    case "failed": String(localized: "Failed")
                    case "cancelled": String(localized: "Cancelled")
                    case "waiting_for_approval": String(localized: "Needs input")
                    default: String(localized: "Running")
                    }
                if let mac = delegated.macName, !mac.isEmpty { return "\(mac) · \(base)" }
                return base
            }()
            OrbitAskStepRow(
                label: delegated.title,
                object: delegated.summary.isEmpty ? nil : delegated.summary,
                isAside: true,
                ending: statusText,
                time: step.finishedAt ?? step.startedAt,
                duration: step.startedAt.flatMap { step.finishedAt?.timeIntervalSince($0) },
                isActive: delegated.status == "running",
                isOpen: nil,
                press: actions.openThread.map { open in { open(delegated.childThreadID) } }
            ) {
                OrbitProviderIcon(providerID: delegated.providerID, fallbackSymbol: "person.2", size: 14, muted: true)
            }
            .help(delegated.title)
        } else {
            let object = object
            VStack(alignment: .leading, spacing: 4) {
                OrbitAskStepRow(
                    label: OrbitAskWorkSummary.label(of: step, isNamed: object != nil), object: object,
                    isCode: category == .command && step.page == nil,
                    isAside: OrbitAskWorkSummary.intent(of: step) != nil, lines: .init(of: [step]), ending: ending,
                    time: step.startedAt, duration: step.startedAt.flatMap { step.finishedAt?.timeIntervalSince($0) },
                    isActive: step.isActive, isOpen: opens ? isOpen : nil, press: press
                ) {
                    if let address = step.page?.address {
                        OrbitAskSiteIcon(address: address)
                    } else {
                        Image(systemName: OrbitAskWorkSummary.symbol(for: step.toolName, kind: step.kind))
                    }
                }
                .help(step.page?.address ?? OrbitAskWorkSummary.scrubbedDetail(for: step) ?? "")
                .contextMenu { items }
                if isOpen {
                    OrbitAskStepDetail(step: step, work: work, picture: picture, actions: actions)
                        .padding(.bottom, 6)
                        .transition(.opacity)
                        .environment(\.orbitAskSource, OrbitAskSource(.step(step.id), of: turn))
                }
            }
            .task {
                // Opened before the turn went out of sight.
                if isOpen, work == nil { read = await actions.work(step) }
            }
            .onChange(of: quoting?.goal, initial: true) { _, goal in
                if let goal = goal?.quote, goal.turnID == turn.id, goal.place == .step(step.id), !isOpen { press?() }
            }
        }
    }

    // MARK: - Actions

    private var press: (() -> Void)? {
        if opens {
            return {
                Task {
                    // Read first, so it opens at its full height.
                    if !isOpen, work == nil { read = await actions.work(step) }
                    toggle { places?.toggle(step.id, of: turn.id) }
                }
            }
        }
        return step.page.map { page in { actions.openPage(page) } }
    }

    @ViewBuilder private var items: some View {
        Group {
            if let page = step.page {
                Button("Go to Page", systemImage: "arrow.up.forward.app") { actions.openPage(page) }
            }
            if let file, file.hasPrefix("/") {
                if let reveal = actions.revealPath {
                    Button("Show in Finder", systemImage: "folder") { reveal(file) }
                }
                Button("Copy Path", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(file) }
            }
            if let command = work?.command {
                Button("Copy Command", systemImage: "terminal") { OrbitAskMarkdownView.copyString(command) }
            }
            if let output = work?.output {
                Button("Copy Output", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(output) }
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// The icon of the site at `address`, or its first letter until there is one.
private struct OrbitAskSiteIcon: View {
    // MARK: - Static Variables

    private static let size: CGFloat = 15

    // MARK: - Variables

    let address: String

    @State private var image: Image?

    // MARK: - Body

    var body: some View {
        let url = URL(string: address)
        Group {
            if let image {
                image.resizable().interpolation(.high).scaledToFit()
            } else {
                OrbitSiteLetterTile(name: url?.host()?.replacing(/^www\./, with: "") ?? "", size: Self.size)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        .accessibilityHidden(true)
        .task(id: url?.host()) {
            guard let url, let host = url.host(), let scheme = url.scheme else { return }
            let origin = CredentialOrigin(scheme: scheme, host: host, port: url.port ?? (scheme == "http" ? 80 : 443))
            image = await BrowserSiteIconStore.shared.icon(for: origin).flatMap(OrbitSettingsPlatform.image)
        }
    }
}

extension EnvironmentValues {
    /// Whether steps in a group have room for little more than their words, so each says when only once it is open.
    @Entry var orbitAskStepsAreNarrow = false
}
