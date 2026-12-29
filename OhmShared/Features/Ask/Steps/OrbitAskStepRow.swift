import OhmCore
import SwiftUI

/// Actions a step row can perform beyond opening; platform-specific actions stay nil elsewhere.
struct OrbitAskStepActions {
    // MARK: - Variables

    var folder: String?
    var work: (BrowserAskStep) async -> AgentStepWork? = { $0.work }
    var openPage: (AgentStepWork.Page) -> Void = { _ in }
    var openLink: (URL) -> Void = { _ in }
    var revealPath: ((String) -> Void)?
    var revealMemoryPath: ((String) -> Void)?
    var forgetMemory: ((String) -> Void)?
    var ask: AskSessionStore?
    var openChat: ((UUID) -> Void)?

    // MARK: - Actions

    /// Opens the chat an agent named `id`, if it is here and may show.
    @MainActor
    func opening(_ id: UUID?) -> (() -> Void)? {
        guard let openChat, let chat = id.flatMap({ ask?.namedChat($0) }) else { return nil }
        return { openChat(chat.id) }
    }

    /// `path` shortened relative to `folder` when possible, otherwise its filename.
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
    static let indent: CGFloat = 16
    static let quiet = Color.primary.opacity(0.64)
    static let font = Font.orbitAsk(14, iOS: .subheadline)
}

struct OrbitAskChevron: View {
    let isOpen: Bool
    var body: some View {
        Image(systemName: "chevron.right").font(.orbitAsk(10, weight: .semibold, iOS: .caption2))
            .foregroundStyle(.tertiary).rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
    }
}

/// One timeline line: icon, label/object, optional diff counts, timestamp, and chevron.
struct OrbitAskStepRow<Icon: View>: View {
    // MARK: - Variables

    let label: String
    var object: String?
    var isCode = false
    var isAside = false
    var lines: OrbitAskWorkSummary.Lines?
    var ending: String?
    var time: Date?
    var duration: TimeInterval?
    var isActive = false
    var isOpen: Bool?
    /// What the row says of itself under the pointer, above when it was.
    var hint: String?
    var press: (() -> Void)?
    @ViewBuilder let icon: Icon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.orbitAskStepsAreNarrow) private var isNarrow

    private var showsTime: Bool {
        #if os(macOS)
            isOpen == true
        #else
            !isNarrow || isOpen == true
        #endif
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let press { Button(action: press) { line }.buttonStyle(.plain) } else { line }
        }
        .help([hint ?? "", moment].filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
        .accessibilityValue(isOpen.map { Text($0 ? "Expanded" : "Collapsed") } ?? Text(verbatim: ""))
    }

    // MARK: - Actions - Subviews

    private var line: some View {
        HStack(spacing: 6) {
            icon.font(.orbitAsk(14, iOS: .subheadline))
                .foregroundStyle(OrbitAskStepMetrics.quiet).frame(width: OrbitAskStepMetrics.iconWidth)
            ZStack(alignment: .leading) {
                if isActive {
                    OrbitActivityShimmer(reduceMotion: reduceMotion) { words }.transition(.opacity)
                } else {
                    words.foregroundStyle(OrbitAskStepMetrics.quiet).transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : OrbitAskWorkTimelineView.motion, value: isActive)
            if let lines { OrbitAskLineCounts(lines: lines) }
            Spacer(minLength: 8)
            Group {
                if let ending { Text(verbatim: ending) }
                if let time, showsTime {
                    Text(verbatim: time.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                }
            }
            .font(.orbitAsk(11.5, iOS: .caption)).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
            if let isOpen { OrbitAskChevron(isOpen: isOpen) }
        }
        .frame(minHeight: OrbitAskStepMetrics.rowHeight).contentShape(Rectangle())
    }
    private var words: some View {
        HStack(spacing: 5) {
            Text(verbatim: label).lineLimit(1).layoutPriority(1)
            if let object {
                Text(verbatim: object)
                    .font(isCode ? .orbitAsk(12.5, design: .monospaced, iOS: .footnote) : OrbitAskStepMetrics.font)
                    .lineLimit(1).truncationMode(isCode ? .tail : .middle).opacity(isAside ? 0.7 : 1)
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

/// Added and removed line counts for a change.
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
        .font(.orbitAsk(12, iOS: .caption)).monospacedDigit().fixedSize().accessibilityElement()
        .accessibilityLabel("\(lines.added) lines added, \(lines.removed) removed")
    }
}

/// A thought row: its first line collapsed, full Markdown when expanded.
struct OrbitAskThoughtView: View {
    // MARK: - Variables

    let id: String
    let text: String
    let toggle: (() -> Void) -> Void
    @ScaledMetric(relativeTo: .subheadline) private var size = OrbitAskStepMetrics.thoughtSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            ) { toggle { places?.toggle(id, of: source?.turnID) } }
            if isOpen {
                OrbitAskMarkdownView(text: text, fontSize: size, isMuted: true)
                    .padding(.leading, OrbitAskStepMetrics.iconWidth + 6).padding(.bottom, 6)
                    .transformEnvironment(\.orbitAskWidth) {
                        $0 = $0.map { max(0, $0 - OrbitAskStepMetrics.iconWidth - 6) }
                    }
                    .clipped()
                    .transition(OrbitAskWorkTimelineView.reveal(reduceMotion: reduceMotion))
            }
        }
        .onChange(of: quoting?.leads(to: source) == true, initial: true) {
            if $1, let quote = quoting?.goal?.quote, Self.has(quote, in: text) {
                places?.setOpen(id, of: source?.turnID)
            }
        }
    }

    // MARK: - Actions

    /// Whether `text` contains `quote` ignoring Markdown punctuation.
    static func has(_ quote: ChatQuote, in text: String) -> Bool {
        text.filter(\.isLetter).contains(quote.text.filter(\.isLetter))
    }
}

/// A step row and its expandable work detail; page steps navigate to the page instead.
struct OrbitAskStepView: View {
    // MARK: - Variables

    let step: BrowserAskStep
    let turn: BrowserAskTurn
    let actions: OrbitAskStepActions
    let toggle: (() -> Void) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.orbitAskQuoting) private var quoting
    @Environment(\.orbitAskPlaces) private var places
    @State private var read: AgentStepWork?
    private var isOpen: Bool { places?.isOpen(step.id, of: turn.id) == true }
    private var work: AgentStepWork? { step.work ?? read }
    private var picture: String? { step.picture(in: actions.folder) }
    private var opens: Bool { step.hasWork || picture != nil }
    private var category: OrbitAskWorkSummary.Category {
        OrbitAskWorkSummary.category(for: step.toolName, kind: step.kind)
    }
    private var detail: String? { OrbitAskWorkSummary.scrubbedDetail(for: step) }
    private var file: String? { category == .edit || category == .read ? detail : nil }
    private var object: String? {
        if let page = step.page, category != .search {
            return page.title.flatMap { $0.isEmpty ? nil : $0 } ?? page.address.flatMap { URL(string: $0)?.host() }
        }
        guard OrbitAskWorkSummary.intent(of: step) == nil else { return nil }
        return file.map(actions.name(ofFile:)) ?? detail
    }
    private var ending: String? {
        if step.wasInterrupted == true { return String(localized: "Interrupted") }
        if let code = step.exitCode, code != 0 { return String(localized: "Exit \(code)") }
        guard step.isError else { return nil }
        return category == .question ? String(localized: "No answer") : String(localized: "Failed")
    }

    // MARK: - Body

    var body: some View {
        if step.delegated != nil || step.chatID != nil {
            OrbitAskChatRow(step, actions: actions)
        } else {
            let object = object
            VStack(alignment: .leading, spacing: 4) {
                OrbitAskStepRow(
                    label: OrbitAskWorkSummary.label(of: step, isNamed: object != nil), object: object,
                    isCode: category == .command && step.page == nil,
                    isAside: OrbitAskWorkSummary.intent(of: step) != nil, lines: .init(of: [step]), ending: ending,
                    time: step.startedAt, duration: step.startedAt.flatMap { step.finishedAt?.timeIntervalSince($0) },
                    isActive: step.isActive, isOpen: opens ? isOpen : nil,
                    hint: step.page?.address ?? detail, press: press
                ) {
                    if let address = step.page?.address {
                        OrbitAskSiteIcon(address: address)
                    } else {
                        Image(systemName: OrbitAskWorkSummary.symbol(for: step.toolName, kind: step.kind))
                    }
                }
                .contextMenu { items }
                if isOpen {
                    OrbitAskStepDetail(step: step, work: work, picture: picture, actions: actions)
                        .padding(.bottom, 6)
                        .clipped()
                        .transition(OrbitAskWorkTimelineView.reveal(reduceMotion: reduceMotion))
                        .environment(\.orbitAskSource, OrbitAskSource(.step(step.id), of: turn))
                }
            }
            .task { if isOpen, work == nil { read = await actions.work(step) } }
            .onChange(of: quoting?.goal, initial: true) { _, goal in
                if let quote = goal?.quote, quote.turnID == turn.id, quote.place == .step(step.id), !isOpen { press?() }
            }
        }
    }

    // MARK: - Actions

    private var press: (() -> Void)? {
        guard opens else { return step.page.map { page in { actions.openPage(page) } } }
        return {
            Task {
                if !isOpen, work == nil { read = await actions.work(step) }
                toggle { places?.toggle(step.id, of: turn.id) }
            }
        }
    }

    @ViewBuilder private var items: some View {
        Group {
            if let page = step.page {
                Button("Go to Page", systemImage: "arrow.up.forward.app") { actions.openPage(page) }
            }
            if let file, file.hasPrefix("/") {
                if let reveal = actions.revealPath { Button("Show in Finder", systemImage: "folder") { reveal(file) } }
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

private struct OrbitAskSiteIcon: View {
    // MARK: - Static Variables

    private static let size: CGFloat = 15

    // MARK: - Variables

    let address: String
    @State private var icon: FaviconAssets.Image?

    // MARK: - Body

    var body: some View {
        let url = URL(string: address)
        Group {
            if let icon, let image = OrbitFaviconCache.shared.image(for: icon, targetPoints: Self.size) {
                #if os(macOS)
                    let picture = Image(nsImage: image)
                #else
                    let picture = Image(uiImage: image)
                #endif
                picture.resizable().interpolation(.high).scaledToFit()
            } else {
                OrbitSiteLetterTile(name: url?.host()?.replacing(/^www\./, with: "") ?? "", size: Self.size)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous)).accessibilityHidden(true)
        .task(id: url?.host()) {
            guard let url, let host = url.host(), let scheme = url.scheme else { return }
            let origin = CredentialOrigin(scheme: scheme, host: host, port: url.port ?? (scheme == "http" ? 80 : 443))
            icon = await BrowserSiteIconStore.shared.icon(for: origin).map(FaviconAssets.Image.init)
        }
    }
}

extension EnvironmentValues {
    /// Whether steps in a group are narrow enough to hide timestamps until expanded.
    @Entry var orbitAskStepsAreNarrow = false
}
